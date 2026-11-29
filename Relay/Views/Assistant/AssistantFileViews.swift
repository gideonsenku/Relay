//
//  AssistantFileViews.swift
//  Relay
//
//  Files in the assistant chat: attachments waiting to be sent, attachments on a
//  sent message, and files the assistant exported. Tapping opens Quick Look.
//

import PhotosUI
import SwiftUI
import UIKit

// MARK: - Pieces

/// An SF Symbol for a file.
func assistantFileIcon(_ file: AssistantFile) -> String {
    switch file.kind {
    case .image: return "photo"
    case .pdf: return "doc.richtext"
    case .text:
        switch (file.name as NSString).pathExtension.lowercased() {
        case "json": return "curlybraces"
        case "js", "mjs", "py", "sh", "swift", "ts": return "chevron.left.forwardslash.chevron.right"
        case "csv": return "tablecells"
        case "conf", "ini", "plist", "yaml", "yml", "toml": return "gearshape"
        default: return "doc.text"
        }
    }
}

/// An image file's thumbnail, decoded off the main thread.
struct AssistantImageThumbnail: View {
    let url: URL?
    let side: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.bgMuted
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundColor(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: url) {
            guard let url else { return }
            let pixels = side * UIScreen.main.scale
            image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: pixels, height: pixels))
            }.value
        }
    }
}

/// A file as a compact chip: icon, name, size.
private struct AssistantFileChip: View {
    let file: AssistantFile

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: assistantFileIcon(file))
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.accent)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file.sizeText)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 220, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bgCard))
    }
}

@MainActor
private func preview(_ file: AssistantFile, among files: [AssistantFile], url: (AssistantFile) -> URL?) {
    let available = files.compactMap { candidate in url(candidate).map { (candidate, $0) } }
        .filter { FileManager.default.fileExists(atPath: $0.1.path) }
    guard let index = available.firstIndex(where: { $0.0.id == file.id }) else { return }
    FilePresenter.preview(available.map(\.1), selecting: index)
}

// MARK: - Pending

/// Attachments picked for the next message, above the input field.
struct AssistantPendingAttachmentsBar: View {
    let files: [AssistantFile]
    let importing: Int
    let url: (AssistantFile) -> URL?
    let remove: (AssistantFile) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files) { file in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            preview(file, among: files, url: url)
                        } label: {
                            if file.kind == .image {
                                AssistantImageThumbnail(url: url(file), side: 52)
                            } else {
                                AssistantFileChip(file: file)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("附件 \(file.name)")

                        Button {
                            remove(file)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.white, Color.black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("移除 \(file.name)")
                    }
                }
                ForEach(0..<importing, id: \.self) { _ in
                    ProgressView()
                        .frame(width: 52, height: 52)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.bgMuted))
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 4)
        }
    }
}

// MARK: - Sent

/// The attachments of a sent message, above its bubble.
struct AssistantSentAttachments: View {
    let files: [AssistantFile]
    let url: (AssistantFile) -> URL?

    private var images: [AssistantFile] { files.filter { $0.kind == .image } }
    private var documents: [AssistantFile] { files.filter { $0.kind != .image } }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !images.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(76), spacing: 6), count: min(images.count, 3)),
                          alignment: .trailing, spacing: 6) {
                    ForEach(images) { file in
                        Button {
                            preview(file, among: files, url: url)
                        } label: {
                            AssistantImageThumbnail(url: url(file), side: 76)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("附件 \(file.name)")
                    }
                }
            }
            ForEach(documents) { file in
                Button {
                    preview(file, among: files, url: url)
                } label: {
                    AssistantFileChip(file: file)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("附件 \(file.name)")
            }
        }
    }
}

// MARK: - Exported

/// A file the assistant made: open it, or share it out.
struct AssistantFileCard: View {
    let file: AssistantFile
    let url: URL?

    private var exists: Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                if let url, exists { FilePresenter.preview([url]) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: assistantFileIcon(file))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.accent)
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accent.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(exists ? "\(file.sizeText) · 点按预览" : "文件已不存在")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!exists)
            .accessibilityLabel("预览 \(file.name)")

            Button {
                if let url, exists { FilePresenter.share([url]) }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.accent)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .disabled(!exists)
            .accessibilityLabel("分享 \(file.name)")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bgCard))
    }
}

// MARK: - Photo picker

/// The system photo picker, several photos at once. No library permission needed.
struct AssistantPhotoPicker: UIViewControllerRepresentable {
    let limit: Int
    let onFinish: ([NSItemProvider]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = max(limit, 1)
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onFinish: ([NSItemProvider]) -> Void

        init(onFinish: @escaping ([NSItemProvider]) -> Void) { self.onFinish = onFinish }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onFinish(results.map(\.itemProvider))
        }
    }
}
