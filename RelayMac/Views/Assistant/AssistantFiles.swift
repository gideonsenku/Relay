//
//  AssistantFiles.swift
//  RelayMac
//
//  Files in the conversation: attachments waiting in the composer, attachments
//  on a sent message, and files the assistant exported. A click opens Quick
//  Look; a double-click opens the file in its app; the context menu reveals it
//  in Finder, saves a copy or copies it. Files can be dragged out.
//

import AppKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

enum AssistantFileSymbol {
    static func name(for file: AssistantFile) -> String {
        switch file.kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .text:
            switch (file.name as NSString).pathExtension.lowercased() {
            case "json": return "curlybraces"
            case "js", "mjs", "py", "sh", "swift", "ts": return "chevron.left.forwardslash.chevron.right"
            case "csv": return "tablecells"
            case "conf", "ini", "plist", "yaml", "yml", "toml": return "gearshape"
            case "log": return "text.alignleft"
            default: return "doc.text"
            }
        }
    }
}

@MainActor
enum AssistantFileActions {
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    /// 存储为…: a copy wherever the user picks (the conversation keeps its own).
    static func saveCopy(_ url: URL, toast: ToastManager) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        if let type = UTType(filenameExtension: url.pathExtension) { panel.allowedContentTypes = [type] }
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let target = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.copyItem(at: url, to: target)
                toast.showToast(message: "已存储「\(target.lastPathComponent)」")
            } catch {
                toast.showToast(message: "存储失败：\(error.localizedDescription)")
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }
}

/// One file: thumbnail or icon, name, size. Quick Look on click.
struct AssistantFileChip: View {
    let file: AssistantFile
    let url: URL?
    /// Shown as a small × on the chip (attachments not sent yet).
    var remove: (() -> Void)?

    @EnvironmentObject private var toastManager: ToastManager
    @Environment(\.accentPalette) private var palette
    @State private var preview: URL?

    private var exists: Bool {
        url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    var body: some View {
        HStack(spacing: 8) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(exists ? file.sizeText : "文件已不存在")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("移除「\(file.name)」")
                .accessibilityLabel("移除 \(file.name)")
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, remove == nil ? 10 : 6)
        .padding(.vertical, 5)
        .frame(maxWidth: 240, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(count: 2) { if exists, let url { AssistantFileActions.open(url) } }
        .onTapGesture { if exists { preview = url } }
        .quickLookPreview($preview)
        .onDrag {
            guard exists, let url else { return NSItemProvider() }
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
        }
        .contextMenu { menu }
        .help("\(file.name)：单击快速查看，连按打开")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("文件 \(file.name)，\(file.sizeText)")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var icon: some View {
        if file.kind == .image {
            AssistantImageThumbnail(url: url, side: 30)
        } else {
            Image(systemName: AssistantFileSymbol.name(for: file))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.softText)
                .frame(width: 30, height: 30)
                .background(palette.soft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    @ViewBuilder
    private var menu: some View {
        if let url, exists {
            Button("快速查看") { preview = url }
            Button("打开") { AssistantFileActions.open(url) }
            Button("在访达中显示") { AssistantFileActions.reveal(url) }
            Divider()
            Button("存储为…") { AssistantFileActions.saveCopy(url, toast: toastManager) }
            Button("拷贝") { AssistantFileActions.copy(url) }
        }
        if let remove {
            Divider()
            Button("移除", action: remove)
        }
    }
}

/// An image file's thumbnail, decoded off the main thread.
struct AssistantImageThumbnail: View {
    let url: URL?
    let side: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .task(id: url) {
            guard let url else { return }
            let pixels = Int(side * displayScale)
            let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            image = cgImage.map { NSImage(cgImage: $0, size: NSSize(width: side, height: side)) }
        }
    }
}

/// Files on a sent message (right-aligned above the bubble) or waiting in the composer.
struct AssistantFileRow: View {
    let files: [AssistantFile]
    let url: (AssistantFile) -> URL?
    var alignment: HorizontalAlignment = .leading
    var remove: ((AssistantFile) -> Void)?
    var importing = 0

    var body: some View {
        AssistantFlowLayout(spacing: 6, alignment: alignment) {
            ForEach(files) { file in
                AssistantFileChip(file: file, url: url(file), remove: remove.map { remove in { remove(file) } })
            }
            ForEach(0..<importing, id: \.self) { _ in
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 40, height: 40)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}

// MARK: - Flow layout

/// Wraps its children onto as many rows as the width needs (tool steps, file chips).
struct AssistantFlowLayout: Layout {
    var spacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x: CGFloat
            switch alignment {
            case .trailing: x = bounds.maxX - row.width
            case .center: x = bounds.midX - row.width / 2
            default: x = bounds.minX
            }
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                let width = min(size.width, bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(width: width, height: size.height))
                x += width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let width = min(size.width, maxWidth)
            if !current.indices.isEmpty, current.width + spacing + width > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
