//
//  AppDetailPanel.swift
//  RelayMac
//
//  The selected app beside the list (方向 D): icon, name and the run button,
//  the last run as a strip that opens its log, then 设置 / 会话 / 脚本 / 数据 /
//  运行记录 under underlined tabs (⌃⇥ cycles them). Setting edits stay local
//  until ⌘S or the floating save bar, and each edit is undoable with ⌘Z.
//

import SwiftUI

enum AppDetailTab: String, CaseIterable, Identifiable {
    case settings, sessions, scripts, data, runs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .settings: return "设置"
        case .sessions: return "会话"
        case .scripts: return "脚本"
        case .data: return "数据"
        case .runs: return "运行记录"
        }
    }
}

/// The panel's tab, kept by the apps page so the 应用 menu's 管理会话… can switch it.
@MainActor
final class AppPanelState: ObservableObject {
    @Published var tab: AppDetailTab = .settings
}

struct AppDetailPanel: View {
    let app: AppModel
    @ObservedObject var state: AppPanelState
    let close: () -> Void

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var catalog: AppCatalog
    @Environment(\.undoManager) private var undoManager
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var runs = RunHistory.shared

    /// Held, not observed: only the settings rows, the save bar and the editor
    /// commands follow each keystroke.
    @State private var drafts = SettingDrafts()
    @State private var position = ScrollPosition(edge: .top)
    @State private var showClearConfirm = false
    @State private var showImportSession = false
    @State private var showNewTask = false

    var body: some View {
        // Before the rows read it; not in onAppear, which would publish and redraw the panel twice.
        let _ = drafts.prepare(app: app, datas: boxModel.boxData.datas)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                lastRunStrip
                    .padding(.top, 14)
                RTabBar(selection: $state.tab, tabs: tabs.map { ($0, $0.title, count(for: $0)) })
                    .padding(.top, 8)
            }
            .padding(.top, 18)
            .padding(.leading, 20)
            .padding(.trailing, 16)

            ScrollView {
                tabContent
                    .padding(.leading, 20)
                    .padding(.trailing, 18)
                    .padding(.bottom, 96)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition($position)
            .onChange(of: state.tab) { position.scrollTo(edge: .top) }
        }
        .overlay(alignment: .bottom) {
            AppSaveBar(drafts: drafts, app: app, save: save, revert: revert)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .modifier(AppEditorCommands(drafts: drafts, app: app, save: save, revert: revert, cycleTab: cycleTab))
        .onAppear {
            if !tabs.contains(state.tab) { state.tab = .settings }
        }
        .confirmationDialog("清除「\(app.name)」的全部数据？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                boxModel.clearAppDatas(app: app)
                toastManager.showToast(message: "已清除")
            }
        } message: {
            Text("会把这个应用的 \(app.keys?.count ?? 0) 个键写成空值。删掉的数据无法恢复，可以先保存为会话。")
        }
        .sheet(isPresented: $showImportSession) {
            NavigationStack {
                MacImportSessionView()
                    .environmentObject(boxModel)
                    .environmentObject(toastManager)
            }
            .frame(minWidth: 640, minHeight: 420)
        }
        .sheet(isPresented: $showNewTask) {
            NewTaskSheet(appID: app.id) { task in
                TaskScheduler.shared.add(task)
                AppServices.shared.nav.open(.task(id: task.id))
            }
            .themedAccent()
            .environmentObject(AppServices.shared.catalog)
            .environmentObject(AppServices.shared.boxModel)
            .environmentObject(ApiManager.shared)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconView(app: app, size: 44, isDark: IconDarkness.isDark(colorScheme: colorScheme))
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(RFont.title)
                    .foregroundStyle(RColor.text)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(subtitle)
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(subtitle)
            }
            .padding(.top, 1)
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button {
                    guard !isRunning else { return }
                    AppServices.shared.run([app])
                } label: {
                    RunButtonLabel(title: "运行", isRunning: isRunning, onAccentFill: true, spinnerSize: .mini)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.rPrimary)
                .disabled(RunHistory.primaryScript(of: app) == nil)
                .help(isRunning ? "正在运行「\(app.name)」…" : "运行脚本 (⌘↩)")
                .padding(.trailing, 4)

                Button {
                    _ = AppActions.toggleFavorite([app.id], boxModel: boxModel)
                } label: {
                    Label(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "star.fill" : "star")
                }
                .buttonStyle(RIconButtonStyle(tint: isFavorite ? RColor.star : nil))
                .help(isFavorite ? "取消收藏 (⌘D)" : "收藏 (⌘D)")

                moreMenu

                Button(action: close) {
                    Label("关闭", systemImage: "xmark")
                }
                .buttonStyle(.rIcon)
                .help("关闭 (esc)")
            }
            .fixedSize()
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("拷贝应用 ID") {
                AppActions.copyIDs([app.id])
                toastManager.showToast(message: "已拷贝应用 ID：\(app.id)")
            }
            Button("拷贝数据 JSON", action: copyAppDatas)
                .disabled((app.keys ?? []).isEmpty)
            if let url = AppActions.webURL(appID: app.id) {
                Button("在网页端打开") { PlatformBridge.open(url) }
            }
            Button("导入会话…") { showImportSession = true }
            Button("定时运行…") { showNewTask = true }
                .disabled(RunHistory.primaryScript(of: app) == nil && (app.scripts ?? []).isEmpty)
            Divider()
            Button("清除数据…", role: .destructive) { showClearConfirm = true }
                .disabled((app.keys ?? []).isEmpty)
        } label: {
            Label("更多操作", systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.rIcon)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
    }

    /// "官方订阅 · jd · 3 个脚本".
    private var subtitle: String {
        var parts = [catalog.groupNameByApp[app.id] ?? "", app.id]
        let scripts = scripts.count
        if scripts > 0 { parts.append("\(scripts) 个脚本") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The last run: dot or spinner, the result and when; opens the run.
    @ViewBuilder
    private var lastRunStrip: some View {
        let record = runs.last(appId: app.id)
        let runState = RunState(record: record, queued: runs.queuedAppIDs.contains(app.id),
                                runnable: RunHistory.primaryScript(of: app) != nil)
        Button {
            if let record { AppServices.shared.nav.open(.run(id: record.id)) }
        } label: {
            HStack(spacing: 8) {
                LastRunIndicator(state: runState)
                Text(record == nil ? runState.text : (record!.isRunning ? "运行中…" : (record!.failed ? "上次失败" : "上次成功")))
                    .font(RFont.smallMedium)
                    .foregroundStyle(record?.failed == true ? RColor.err : (record == nil ? RColor.text2 : RColor.text))
                if let record {
                    Text(stripMeta(record))
                        .font(RFont.small)
                        .foregroundStyle(record.failed ? RColor.err.opacity(0.85) : RColor.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                if record != nil {
                    HStack(spacing: 2) {
                        Text("日志")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RColor.sunken, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RColor.line2, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(record == nil)
        .help(runState.help)
    }

    private func stripMeta(_ record: RunRecord) -> String {
        if record.isRunning { return record.scriptFileName }
        let when = AppDetailFormat.time(record.startedAt)
        if record.failed, let failure = record.failureSummary { return "\(when) · \(failure)" }
        return "\(when) · 用时 \(record.durationText)"
    }

    // MARK: Tabs

    private var tabs: [AppDetailTab] {
        var tabs: [AppDetailTab] = [.settings, .sessions]
        if !scripts.isEmpty { tabs.append(.scripts) }
        if !(app.keys ?? []).isEmpty { tabs.append(.data) }
        tabs.append(.runs)
        return tabs
    }

    private func count(for tab: AppDetailTab) -> Int? {
        switch tab {
        case .sessions: return boxModel.boxData.sessions.filter { $0.appId == app.id }.count
        case .scripts: return scripts.count
        default: return nil
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch state.tab {
        case .settings:
            AppSettingsTab(app: app, drafts: drafts)
        case .sessions:
            AppSessionsTab(app: app, showImport: { showImportSession = true })
        case .scripts:
            AppScriptsTab(app: app, scripts: scripts)
        case .data:
            AppDataTab(app: app, clear: { showClearConfirm = true })
        case .runs:
            AppRunsTab(app: app)
        }
    }

    private func cycleTab(by delta: Int) {
        guard let index = tabs.firstIndex(of: state.tab) else { return }
        state.tab = tabs[(index + delta + tabs.count) % tabs.count]
    }

    private var scripts: [RunScript] {
        AppDetailActions.scripts(of: app)
    }

    private var isFavorite: Bool {
        boxModel.boxData.usercfgs?.favapps.contains(app.id) ?? false
    }

    /// Running, or waiting its turn in a batch.
    private var isRunning: Bool {
        runs.isBusy(appId: app.id)
    }

    // MARK: Saving

    private func save() {
        let changed = drafts.changed(in: app)
        guard !changed.isEmpty else { return }
        boxModel.saveSettings(changed)
        drafts.markSaved()
        undoManager?.removeAllActions(withTarget: drafts)
        toastManager.showToast(message: "已保存 \(changed.count) 项设置")
    }

    private func revert() {
        drafts.revert()
        undoManager?.removeAllActions(withTarget: drafts)
    }

    /// Same shape as the web UI's copy: `{ key: value }` with values in their stored types.
    private func copyAppDatas() {
        var result: [String: JSONValue] = [:]
        for key in app.keys ?? [] {
            result[key] = boxModel.boxData.datas[key] ?? .null
        }
        PlatformBridge.copyToPasteboard(JSONValue.object(result).prettyJSONText)
        toastManager.showToast(message: "已拷贝数据")
    }
}

private struct LastRunIndicator: View {
    let state: RunState
    @Environment(\.accentPalette) private var palette

    var body: some View {
        state.indicator(palette: palette)
    }
}

// MARK: - Save bar

/// "N 项改动未保存 · 还原 · 保存 ⌘S", floating at the bottom while there are edits.
private struct AppSaveBar: View {
    @ObservedObject var drafts: SettingDrafts
    let app: AppModel
    let save: () -> Void
    let revert: () -> Void

    @Environment(\.accentPalette) private var palette

    var body: some View {
        let count = drafts.changed(in: app).count
        ZStack {
            if count > 0 {
                RFloatingBar {
                    RDot(color: palette.fill, size: 6)
                    Text("\(count) 项改动未保存")
                        .font(RFont.smallMedium)
                        .foregroundStyle(RColor.text)
                    Spacer(minLength: 8)
                    Button("还原", action: revert)
                        .buttonStyle(.rGhost)
                        .help("还原未保存的改动")
                    Button(action: save) {
                        HStack(spacing: 6) {
                            Text("保存")
                            Text("⌘S").foregroundStyle(palette.onFillSecondary)
                        }
                    }
                    .buttonStyle(.rPrimary)
                    .help("保存到 BoxJS (⌘S)")
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: count > 0)
    }
}

/// ⌘S, revert and ⌃⇥ for the menu bar; observes the drafts so only this
/// modifier updates as edits come in.
private struct AppEditorCommands: ViewModifier {
    @ObservedObject var drafts: SettingDrafts
    let app: AppModel
    let save: () -> Void
    let revert: () -> Void
    let cycleTab: (Int) -> Void

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.editorCommands, EditorCommandContext(
            hasChanges: drafts.hasChanges(in: app),
            save: save,
            revert: revert,
            nextTab: { cycleTab(1) },
            previousTab: { cycleTab(-1) }
        ))
    }
}

// MARK: - Drafts

/// Setting values as edited, separate from what BoxJS has, so edits can be
/// reviewed, undone and saved together.
@MainActor
final class SettingDrafts: ObservableObject {
    /// Not `@Published`: seeding is silent (nothing has been edited yet), edits announce themselves.
    private var storedValues: [String: JSONValue] = [:]
    private var originals: [String: JSONValue] = [:]
    private var source: (app: AppModel, datas: [String: JSONValue])?
    private var seeded = false

    /// Where the drafts start: the app's values, or the newer ones in BoxJS's `datas`.
    /// Read the first time a value is needed, which is while the panel first draws.
    func prepare(app: AppModel, datas: @autoclosure () -> [String: JSONValue]) {
        guard !seeded, source == nil else { return }
        source = (app, datas())
    }

    private var values: [String: JSONValue] {
        get {
            seedIfNeeded()
            return storedValues
        }
        set {
            seedIfNeeded()
            objectWillChange.send()
            storedValues = newValue
        }
    }

    private func seedIfNeeded() {
        guard !seeded, let source else { return }
        seeded = true
        var seed: [String: JSONValue] = [:]
        for setting in source.app.settings ?? [] {
            // A value saved since the app list was fetched is only in `datas` so far.
            let stored = source.datas[setting.id].flatMap { $0.isNull ? nil : $0 }
            seed[setting.id] = stored ?? setting.val
        }
        storedValues = seed
        originals = seed
        self.source = nil
    }

    func binding(for setting: Setting, undoManager: UndoManager?) -> Binding<JSONValue> {
        Binding(
            get: { self.values[setting.id] ?? setting.val },
            set: { self.set($0, for: setting, undoManager: undoManager) }
        )
    }

    private func set(_ value: JSONValue, for setting: Setting, undoManager: UndoManager?) {
        let old = values[setting.id] ?? setting.val
        guard old != value else { return }
        values[setting.id] = value
        // Text fields keep their own undo while editing; register the rest.
        switch setting.kind {
        case .text, .textarea, .number:
            return
        default:
            undoManager?.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated {
                    target.set(old, for: setting, undoManager: undoManager)
                }
            }
            undoManager?.setActionName("修改设置")
        }
    }

    func isChanged(_ setting: Setting) -> Bool {
        guard let value = values[setting.id] else { return false }
        return value.wireText != originals[setting.id]?.wireText
    }

    func changed(in app: AppModel) -> [Setting] {
        (app.settings ?? []).compactMap { setting in
            guard isChanged(setting), let value = values[setting.id] else { return nil }
            var edited = setting
            edited.val = value
            return edited
        }
    }

    func hasChanges(in app: AppModel) -> Bool {
        (app.settings ?? []).contains(where: isChanged)
    }

    func revert() {
        values = originals
    }

    func markSaved() {
        originals = values
        objectWillChange.send()
    }
}
