//
//  MacBackupDetailView.swift
//  RelayMac
//
//  One backup beside the list (方向 D): its name (renamed in place, ⌘S), the
//  facts, then the payload as read-only JSON with the system find bar.
//  Restoring asks first and offers to back up the current data.
//

import AppKit
import SwiftUI

struct MacBackupDetailView: View {
    let bakId: String
    var close: (() -> Void)? = nil

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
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

    private var bak: GlobalBackup? {
        boxModel.boxData.globalbaks?.first { $0.id == bakId }
    }

    var body: some View {
        if let bak {
            content(for: bak)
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
            REmptyState(systemImage: "archivebox", title: "这个备份已被删除")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Content

    private func content(for bak: GlobalBackup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(for: bak)
            facts(for: bak)
                .padding(.top, 16)
            payloadCard(for: bak)
                .padding(.top, 16)
        }
        .padding(.top, 18)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func header(for bak: GlobalBackup) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                TextField("名称", text: $nameDraft)
                    .focusEffectDisabled()
                    .textFieldStyle(.plain)
                    .font(RFont.title)
                    .foregroundStyle(RColor.text)
                    .onSubmit { saveName(for: bak) }
                    .help("改名后按 ↩ 或 ⌘S 保存")
                Text(subtitle(for: bak))
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button {
                    restoreTarget = bak
                } label: {
                    Label("恢复…", systemImage: "arrow.counterclockwise")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.rPrimary)
                .help("用这个备份覆盖当前数据")
                .disabled(contents.missing.contains(bak.id))
                .padding(.trailing, 4)

                Menu {
                    Button("拷贝 JSON", action: copyJSON)
                        .disabled(json == nil)
                    Button("导出…") {
                        Task { await BackupActions.export(bak, content: payload, toast: toastManager) }
                    }
                    .disabled(payload == nil)
                    Divider()
                    Button("删除…", role: .destructive) { showDeleteConfirm = true }
                } label: {
                    Label("更多操作", systemImage: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(.rIcon)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("拷贝、导出或删除")

                if let close {
                    Button(action: close) {
                        Label("关闭", systemImage: "xmark")
                    }
                    .buttonStyle(.rIcon)
                    .help("关闭 (esc)")
                }
            }
        }
    }

    private func facts(for bak: GlobalBackup) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
            GridRow {
                fact("创建时间", BackupFormat.fullDateText(BackupFormat.date(of: bak)))
                fact("环境", BackupFormat.environment(of: bak) ?? "—")
                fact("BoxJS 版本", BackupFormat.version(of: bak) ?? "—")
            }
            GridRow {
                fact("大小", sizeText)
                fact("内容", summary ?? (isLoading ? "正在读取…" : "—"))
                fact("ID", bak.id, monospaced: true)
            }
        }
    }

    private func fact(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
            Text(value)
                .font(monospaced ? RFont.mono : RFont.small)
                .foregroundStyle(RColor.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .help(value)
    }

    private func payloadCard(for bak: GlobalBackup) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("备份内容")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(RColor.text)
                Spacer()
                Text("⌘F 查找")
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
            payloadView(for: bak)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(RColor.sunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(RColor.line2, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func payloadView(for bak: GlobalBackup) -> some View {
        if let loadError {
            REmptyState(systemImage: "exclamationmark.triangle", title: "没能读取备份内容", message: loadError) {
                Button("重试") { Task { await load(bak) } }
                    .buttonStyle(.rSecondary)
            }
        } else if let json {
            BackupJSONTextView(text: json.count > Self.previewCharLimit
                ? String(json.prefix(Self.previewCharLimit)) + "\n…\n（内容较长，只显示前 \(Self.previewCharLimit / 1000)K 个字符；拷贝或导出可以拿到全部）"
                : json)
        } else if isLoading || payload != nil {
            ProgressView()
                .controlSize(.small)
        } else {
            REmptyState(systemImage: "archivebox", title: "BoxJS 里没有这个备份的内容")
        }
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
                close?()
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
