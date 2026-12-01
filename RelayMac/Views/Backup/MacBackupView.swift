//
//  MacBackupView.swift
//  RelayMac
//
//  BoxJS global backups (方向 D): newest first in a list, the selected one's
//  facts and content in a panel on the right. ↑↓ select, ↩ restores (after
//  asking), ⌘⌫ deletes, esc closes the panel; ⇧⌘B and ⌘O live in the 文件 menu.
//

import AppKit
import SwiftUI

struct MacBackupView: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(MacNavigator.self) var nav
    @ObservedObject private var contents = BackupContentStore.shared
    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    @State private var width: CGFloat = 1000
    @FocusState private var listFocused: Bool
    @State private var deleteTarget: GlobalBackup?
    @State private var restoreTarget: GlobalBackup?
    @State private var renameTarget: GlobalBackup?
    @State private var renameText = ""
    @State private var showNewBackup = false
    @State private var newBackupName = ""

    var body: some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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

    private var content: some View {
        VStack(spacing: 0) {
            RPageHeader(title: "备份", meta: backups.isEmpty ? nil : "\(backups.count) 个") {
                Spacer()
                Button {
                    ImportActions.chooseAndImport()
                } label: {
                    Label("导入 JSON…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.rIcon)
                .help("导入备份 JSON… (⌘O)")
                Button {
                    showNewBackup = true
                } label: {
                    Label("新建备份", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.rPrimary)
                .help("新建备份 (⇧⌘B)")
            }
            if !backups.isEmpty {
                HStack(spacing: 0) {
                    list
                        .frame(maxWidth: .infinity)
                    if let id = nav.selectedBackup, backup(id) != nil {
                        MacBackupDetailView(bakId: id, close: closeDetail)
                            .id(id)
                            .frame(width: min(560, max(400, width * 0.5)))
                            .overlay(alignment: .leading) { RColor.line2.frame(width: 1) }
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.18), value: nav.selectedBackup == nil)
            } else if boxModel.isDataLoaded {
                REmptyState(systemImage: "archivebox", title: "还没有备份",
                            message: "备份保存 BoxJS 里的会话、设置、订阅和应用数据，可以随时恢复。") {
                    HStack(spacing: 8) {
                        Button("新建备份") { showNewBackup = true }
                            .buttonStyle(.rPrimary)
                        Button("导入 JSON…") { ImportActions.chooseAndImport() }
                            .buttonStyle(.rSecondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在载入 BoxJS…").font(RFont.small).foregroundStyle(RColor.text2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var list: some View {
        let compact = nav.selectedBackup != nil
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(rows) { row in
                    BackupListRow(row: row, size: sizeText(row), compact: compact,
                                  selected: row.id == nav.selectedBackup) {
                        nav.selectedBackup = row.id
                        listFocused = true
                    } restore: {
                        restoreTarget = row.bak
                    }
                    .contextMenu { contextMenu(row.bak) }
                }
                Text("恢复会用备份替换 BoxJS 当前的会话、设置、订阅和应用数据，恢复前可以先自动备份一次。↑↓ 选择 · ↩ 恢复 · ⌘⌫ 删除")
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .padding(.horizontal, 10)
                    .padding(.top, 14)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onAppear { listFocused = true }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            moveSelection(by: press.key == .downArrow ? 1 : -1)
            return .handled
        }
        .onKeyPress(.return) {
            guard let bak = backup(nav.selectedBackup) else { return .ignored }
            restoreTarget = bak
            return .handled
        }
        .onKeyPress(.escape) {
            guard nav.selectedBackup != nil else { return .ignored }
            closeDetail()
            return .handled
        }
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers.subtracting(.command).isEmpty, let bak = backup(nav.selectedBackup) else { return .ignored }
            deleteTarget = bak
            return .handled
        }
    }

    @ViewBuilder
    private func contextMenu(_ bak: GlobalBackup) -> some View {
        Button("查看内容") { nav.selectedBackup = bak.id }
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

    private func closeDetail() {
        nav.selectedBackup = nil
        listFocused = true
    }

    private func moveSelection(by step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        let current = nav.selectedBackup.flatMap { ids.firstIndex(of: $0) }
        let next = current.map { min(max($0 + step, 0), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)
        nav.selectedBackup = ids[next]
    }

    // MARK: - Data

    private var backups: [GlobalBackup] {
        boxModel.boxData.globalbaks ?? []
    }

    private var rows: [BackupRow] {
        backups.map { BackupRow($0, bytes: contents.sizes[$0.id]) }.sorted { $0.date > $1.date }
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

/// One backup as the list shows it.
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

/// Name and version, then date, environment and size; 恢复 on hover.
private struct BackupListRow: View {
    let row: BackupRow
    let size: String
    let compact: Bool
    let selected: Bool
    let tap: () -> Void
    let restore: () -> Void

    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.system(size: 13))
                .foregroundStyle(RColor.text2)
                .frame(width: 30, height: 30)
                .background(RColor.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(RFont.bodyMedium)
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                Text(compact ? [BackupFormat.dateText(row.hasDate ? row.date : nil), size].joined(separator: " · ") : (row.detail ?? "—"))
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact {
                Text(BackupFormat.dateText(row.hasDate ? row.date : nil))
                    .frame(width: 110, alignment: .leading)
                    .help(BackupFormat.fullDateText(row.hasDate ? row.date : nil))
                Text(row.env.isEmpty ? "—" : row.env)
                    .frame(width: 90, alignment: .leading)
                    .lineLimit(1)
                Text(size)
                    .font(RFont.mono)
                    .frame(width: 70, alignment: .trailing)
                Button("恢复", action: restore)
                    .buttonStyle(RButtonStyle(kind: .secondary, height: 26))
                    .opacity(hovering || selected ? 1 : 0)
                    .help("用这个备份覆盖当前数据")
            }
        }
        .font(RFont.small)
        .monospacedDigit()
        .foregroundStyle(RColor.text2)
        .padding(.horizontal, 10)
        .frame(height: 52)
        .background(selected ? RSelectionTint.fill(palette, dark: colorScheme == .dark) : (hovering ? RColor.hover : .clear),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "查看", tap)
    }
}
