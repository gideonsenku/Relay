//
//  MacBackupView.swift
//  RelayMac
//
//  BoxJS global backups (design board "备份与 iCloud", without the iCloud
//  parts: Relay for Mac has no iCloud container yet). One centred column: the
//  backups in a sortable native table, newest first, then the keyboard hints.
//  ↩ or a double-click restores (after asking), space opens the content,
//  ⌘⌫ deletes; ⇧⌘B and ⌘O live in the 文件 menu.
//

import AppKit
import SwiftUI

struct MacBackupView: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @ObservedObject private var contents = BackupContentStore.shared

    @State private var selection: GlobalBackup.ID?
    @State private var sortOrder = [KeyPathComparator(\BackupRow.date, order: .reverse)]
    @State private var deleteTarget: GlobalBackup?
    @State private var restoreTarget: GlobalBackup?
    @State private var renameTarget: GlobalBackup?
    @State private var renameText = ""
    @State private var showNewBackup = false
    @State private var newBackupName = ""

    /// Table metrics used to size the box to its rows (the column hugs short lists).
    private static let rowHeight: CGFloat = 48
    private static let chromeHeight: CGFloat = 40

    var body: some View {
        content
            .navigationTitle("备份")
            .navigationSubtitle(backups.isEmpty ? "" : "\(backups.count) 个备份")
            .toolbar { toolbar }
            .task(id: backups.map(\.id)) {
                await contents.loadSizes(for: rows.map(\.id))
            }
            .backupRestoreDialog($restoreTarget, boxModel: boxModel, toast: toastManager)
            .newBackupAlert(isPresented: $showNewBackup, name: $newBackupName, boxModel: boxModel, toast: toastManager)
            .confirmationDialog(
                "删除备份「\(deleteTarget?.name ?? "")」？",
                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { bak in
                Button("删除", role: .destructive) {
                    Task { await boxModel.delGlobalBak(id: bak.id) }
                }
            } message: { _ in
                Text("备份会从 BoxJS 中删除，无法撤销。")
            }
            .alert("重命名备份", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
                TextField("名称", text: $renameText)
                Button("重命名") {
                    let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let target = renameTarget, !name.isEmpty, name != target.name {
                        Task { await boxModel.updateGlobalBak(id: target.id, name: name) }
                    }
                }
                .keyboardShortcut(.defaultAction)
                Button("取消", role: .cancel) {}
            }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if !backups.isEmpty {
            page
        } else if boxModel.isDataLoaded {
            ContentUnavailableView {
                Label("还没有备份", systemImage: "archivebox")
            } description: {
                Text("备份保存 BoxJS 里的会话、设置、订阅和应用数据，可以随时恢复。")
            } actions: {
                Button("新建备份") { showNewBackup = true }
                    .prominentAccentButton()
                Button("导入 JSON…") { ImportActions.chooseAndImport() }
            }
        } else {
            ProgressView("正在载入 BoxJS…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("全部备份")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 4)

            let fullHeight = Self.chromeHeight + Self.rowHeight * CGFloat(rows.count)
            table
                .frame(minHeight: min(fullHeight, Self.chromeHeight + Self.rowHeight * 2), maxHeight: fullHeight)
                .layoutPriority(1)

            footer
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 820)
        .padding(EdgeInsets(top: 12, leading: 32, bottom: 32, trailing: 32))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("名称", value: \.name) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if let detail = row.detail {
                        Text(detail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: Self.rowHeight - 8)
                .help(row.name)
                .onAccentSelection()
            }
            .width(min: 160, ideal: 300)

            TableColumn("日期", value: \.date) { row in
                Text(BackupFormat.dateText(row.hasDate ? row.date : nil))
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .help(BackupFormat.fullDateText(row.hasDate ? row.date : nil))
                    .onAccentSelection()
            }
            .width(min: 96, ideal: 112, max: 160)

            TableColumn("环境", value: \.env) { row in
                Text(row.env.isEmpty ? "—" : row.env)
                    .font(.system(size: 12.5))
                    .foregroundStyle(row.env.isEmpty ? .tertiary : .primary)
                    .lineLimit(1)
                    .onAccentSelection()
            }
            .width(min: 72, ideal: 96, max: 160)

            TableColumn("大小", value: \.bytes) { row in
                Text(sizeText(row))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(row.bytes < 0 ? .tertiary : .primary)
                    .lineLimit(1)
                    .onAccentSelection()
            }
            .width(min: 56, ideal: 72, max: 96)

            TableColumn("") { row in
                Button("恢复") { restoreTarget = row.bak }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("用这个备份覆盖当前数据")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(64)
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .accentTableSelection()
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu(forSelectionType: GlobalBackup.ID.self) { ids in
            if let bak = backup(ids.first) {
                Button("查看内容") { nav.open(.backup(id: bak.id)) }
                Button("恢复…") { restoreTarget = bak }
                Divider()
                Button("重命名…") {
                    renameText = bak.name
                    renameTarget = bak
                }
                Button("导出 JSON…") {
                    Task { await BackupActions.export(bak, content: nil, toast: toastManager) }
                }
                Divider()
                Button("删除…", role: .destructive) { deleteTarget = bak }
            }
        } primaryAction: { ids in
            if let bak = backup(ids.first) { restoreTarget = bak }
        }
        .onKeyPress(.space) {
            guard let bak = backup(selection) else { return .ignored }
            nav.open(.backup(id: bak.id))
            return .handled
        }
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers.subtracting(.command).isEmpty, let bak = backup(selection) else { return .ignored }
            deleteTarget = bak
            return .handled
        }
        .onDeleteCommand {
            if let bak = backup(selection) { deleteTarget = bak }
        }
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("恢复会用备份替换 BoxJS 当前的会话、设置、订阅和应用数据，恢复前可以先自动备份一次。")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("↑↓ 选择 · 空格 查看内容 · ↩ 恢复 · ⌘⌫ 删除")
                .fixedSize()
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                ImportActions.chooseAndImport()
            } label: {
                Label("导入 JSON…", systemImage: "square.and.arrow.down")
            }
            .help("导入备份 JSON… (⌘O)")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                showNewBackup = true
            } label: {
                Label("新建备份", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .prominentAccentButton()
            .help("新建备份 (⇧⌘B)")
        }
        .sharedBackgroundVisibility(.hidden)
    }

    // MARK: - Data

    private var backups: [GlobalBackup] {
        boxModel.boxData.globalbaks ?? []
    }

    private var rows: [BackupRow] {
        backups.map { BackupRow($0, bytes: contents.sizes[$0.id]) }.sorted(using: sortOrder)
    }

    private func backup(_ id: GlobalBackup.ID?) -> GlobalBackup? {
        guard let id else { return nil }
        return backups.first { $0.id == id }
    }

    private func sizeText(_ row: BackupRow) -> String {
        if contents.missing.contains(row.id) { return "空" }
        return BackupFormat.sizeText(row.bytes < 0 ? nil : row.bytes)
    }
}

/// One table row; sort keys are non-optional so every column can sort.
struct BackupRow: Identifiable {
    let bak: GlobalBackup
    let name: String
    let date: Date
    let hasDate: Bool
    let env: String
    /// The BoxJS version the backup was taken on.
    let detail: String?
    /// -1 while unknown.
    let bytes: Int

    var id: String { bak.id }

    init(_ bak: GlobalBackup, bytes: Int?) {
        self.bak = bak
        name = bak.name
        let date = BackupFormat.date(of: bak)
        self.date = date ?? .distantPast
        hasDate = date != nil
        env = BackupFormat.environment(of: bak) ?? ""
        detail = BackupFormat.version(of: bak).map { "BoxJS \($0)" }
        self.bytes = bytes ?? -1
    }
}
