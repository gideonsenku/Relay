//
//  MacBackupDetailView.swift
//  RelayMac
//
//  One backup: a grouped Form with its name (renamed in place, ⌘S) and what it
//  was taken on, then the payload as read-only JSON with the system find bar.
//  Restoring asks first and offers to back up the current data.
//

import AppKit
import SwiftUI

struct MacBackupDetailView: View {
    let bakId: String

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var contents = BackupContentStore.shared

    @State private var nameDraft = ""
    @State private var restoreTarget: GlobalBackup?
    @State private var showDeleteConfirm = false

    @State private var payload: JSONValue?
    @State private var isLoading = false
    @State private var loadError: String?
    /// Pretty JSON, encoded off the main thread so multi-MB backups don't stall layout.
    @State private var json: String?
    @State private var summary: String?

    private static let previewCharLimit = 400_000
    /// The info section, the content header and the Form's insets: what the JSON
    /// box leaves room for so it fills the window without the page scrolling.
    private static let infoHeight: CGFloat = 372
    private static let minPayloadHeight: CGFloat = 280

    private var bak: GlobalBackup? {
        boxModel.boxData.globalbaks?.first { $0.id == bakId }
    }

    var body: some View {
        if let bak {
            content(for: bak)
                .navigationTitle(bak.name)
                .navigationSubtitle(subtitle(for: bak))
                .toolbar { toolbar(for: bak) }
                .focusedSceneValue(\.editorCommands, EditorCommandContext(
                    hasChanges: canSaveName(for: bak),
                    save: { saveName(for: bak) },
                    revert: { nameDraft = bak.name },
                    nextTab: {},
                    previousTab: {}
                ))
                .backupRestoreDialog($restoreTarget, boxModel: boxModel, toast: toastManager)
                .confirmationDialog("删除备份「\(bak.name)」？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                    Button("删除", role: .destructive) { delete(bak) }
                } message: {
                    Text("备份会从 BoxJS 中删除，无法撤销。")
                }
                .task(id: bak.id) {
                    nameDraft = bak.name
                    await load(bak)
                }
                .onChange(of: bak.name) { _, name in nameDraft = name }
        } else {
            ContentUnavailableView("这个备份已被删除", systemImage: "archivebox")
        }
    }

    // MARK: - Content

    private func content(for bak: GlobalBackup) -> some View {
        GeometryReader { proxy in
            Form {
                Section {
                    TextField("名称", text: $nameDraft)
                        .onSubmit { saveName(for: bak) }
                        .help("改名后按 ↩ 或 ⌘S 保存")
                    LabeledContent("创建时间", value: BackupFormat.fullDateText(BackupFormat.date(of: bak)))
                    LabeledContent("环境", value: BackupFormat.environment(of: bak) ?? "—")
                    LabeledContent("BoxJS 版本", value: BackupFormat.version(of: bak) ?? "—")
                    LabeledContent("大小", value: sizeText)
                    LabeledContent("内容", value: summary ?? (isLoading ? "正在读取…" : "—"))
                    LabeledContent("ID") {
                        Text(bak.id)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }

                Section {
                    payloadView(for: bak)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(Self.minPayloadHeight, proxy.size.height - Self.infoHeight))
                        .listRowInsets(EdgeInsets())
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("备份内容")
                        Spacer()
                        Text("⌘F 查找")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder
    private func payloadView(for bak: GlobalBackup) -> some View {
        if let loadError {
            ContentUnavailableView {
                Label("没能读取备份内容", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                Button("重试") { Task { await load(bak) } }
            }
        } else if let json {
            BackupJSONTextView(text: json.count > Self.previewCharLimit
                ? String(json.prefix(Self.previewCharLimit)) + "\n…\n（内容较长，只显示前 \(Self.previewCharLimit / 1000)K 个字符；拷贝或导出可以拿到全部）"
                : json)
        } else if isLoading || payload != nil {
            ProgressView()
                .controlSize(.small)
        } else {
            ContentUnavailableView("BoxJS 里没有这个备份的内容", systemImage: "archivebox")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func toolbar(for bak: GlobalBackup) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                copyJSON()
            } label: {
                Label("拷贝 JSON", systemImage: "doc.on.doc")
            }
            .help("拷贝备份内容 JSON")
            .disabled(json == nil)

            Button {
                Task { await BackupActions.export(bak, content: payload, toast: toastManager) }
            } label: {
                Label("导出…", systemImage: "square.and.arrow.up")
            }
            .help("导出为 JSON 文件，可以在其他设备的 Relay 或 BoxJS 里导入")
            .disabled(payload == nil)

            Button {
                showDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            .help("删除这个备份")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                restoreTarget = bak
            } label: {
                Label("恢复…", systemImage: "arrow.counterclockwise")
                    .labelStyle(.titleAndIcon)
            }
            .prominentAccentButton()
            .help("用这个备份覆盖当前数据")
            .disabled(contents.missing.contains(bak.id))
        }
        .sharedBackgroundVisibility(.hidden)
    }

    // MARK: - Actions

    private func canSaveName(for bak: GlobalBackup) -> Bool {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != bak.name
    }

    private func saveName(for bak: GlobalBackup) {
        guard canSaveName(for: bak) else { return }
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            await boxModel.updateGlobalBak(id: bak.id, name: trimmed)
            if self.bak?.name == trimmed { toastManager.showToast(message: "已重命名") }
        }
    }

    private func delete(_ bak: GlobalBackup) {
        Task { @MainActor in
            await boxModel.delGlobalBak(id: bak.id)
            if self.bak == nil {
                toastManager.showToast(message: "已删除")
                dismiss()
            }
        }
    }

    private func copyJSON() {
        guard let json else { return }
        PlatformBridge.copyToPasteboard(json)
        toastManager.showToast(message: "已拷贝 JSON")
    }

    private func load(_ bak: GlobalBackup) async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let value = try await contents.content(of: bak.id)
            payload = value
            guard let value else {
                json = nil
                summary = nil
                return
            }
            let (text, info) = await Task.detached(priority: .userInitiated) {
                (value.prettyJSONText, BackupFormat.summary(of: value))
            }.value
            json = text.isEmpty ? nil : text
            summary = info
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            appLog(.error, category: .viewModel, "Failed to load backup data: \(error)")
        }
    }

    // MARK: - Text

    private func subtitle(for bak: GlobalBackup) -> String {
        [BackupFormat.dateText(BackupFormat.date(of: bak)), BackupFormat.environment(of: bak), contents.sizes[bak.id].map { BackupFormat.sizeText($0) }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var sizeText: String {
        if contents.missing.contains(bakId) { return "空" }
        if let bytes = contents.sizes[bakId] { return BackupFormat.sizeText(bytes) }
        return isLoading ? "正在读取…" : "—"
    }
}

// MARK: - NSTextView bridge

/// Read-only monospaced JSON over the page's grouped fill, with the find bar.
/// NSTextView lays out lazily, so multi-megabyte backups scroll smoothly.
private struct BackupJSONTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = false
            textView.textColor = .labelColor
            textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            textView.textContainerInset = NSSize(width: 10, height: 10)
            textView.textContainer?.widthTracksTextView = true
            textView.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        textView.scroll(.zero)
    }
}
