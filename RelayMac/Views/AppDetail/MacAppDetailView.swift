//
//  MacAppDetailView.swift
//  RelayMac
//
//  One app: settings, sessions, scripts, stored data and Relay's runs as
//  segmented tabs in the toolbar (⌃⇥ cycles them), each a grouped form in a
//  centred column under the app's header; properties, scripts, keys and recent
//  activity in a trailing inspector (⌥⌘I). Setting edits stay local until ⌘S,
//  and each edit is undoable with ⌘Z.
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

struct MacAppDetailView: View {
    let app: AppModel

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var nav: MacNavigator
    @EnvironmentObject var catalog: AppCatalog
    @Environment(\.undoManager) private var undoManager
    @ObservedObject private var runs = RunHistory.shared
    @ObservedObject private var history = NavigationHistory.shared

    // Held, not observed: the tab and the drafts change often, and only the
    // picker, the page under it and the editor commands depend on them. If this
    // view observed them, every tab switch and keystroke would rebuild the
    // toolbar and the inspector too.
    @State private var drafts = SettingDrafts()
    @State private var tabState = AppDetailTabState()
    @State private var showClearConfirm = false
    @State private var showImportSession = false

    var body: some View {
        AppDetailTabPage(
            state: tabState,
            app: app,
            drafts: drafts,
            scripts: scripts,
            save: save,
            revert: revert,
            showImport: { showImportSession = true },
            clear: { showClearConfirm = true }
        )
            .navigationTitle(app.name)
            .navigationSubtitle(subtitle)
            .toolbar { toolbar }
            .inspector(isPresented: $nav.showInspector) {
                AppInspector(app: app, scripts: scripts, openTab: { [tabState] in tabState.tab = $0 })
                    .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
                    .toolbar {
                        ToolbarSpacer(.flexible)
                        ToolbarItem {
                            inspectorToggle
                        }
                    }
            }
            .focusedSceneValue(\.appCommands, AppCommandContext(
                apps: [app],
                open: nil,
                quickLook: nil,
                manageSessions: { [tabState] in tabState.tab = .sessions },
                clearData: (app.keys ?? []).isEmpty ? nil : { showClearConfirm = true }
            ))
            .modifier(AppEditorCommands(drafts: drafts, app: app, save: save, revert: revert, cycleTab: cycleTab))
            .onAppear {
                drafts.seed(app: app, datas: boxModel.boxData.datas)
                if !tabs.contains(tabState.tab) { tabState.tab = tabs[0] }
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
    }

    // MARK: - Tabs

    private var tabs: [AppDetailTab] {
        var tabs: [AppDetailTab] = [.settings, .sessions]
        if !scripts.isEmpty { tabs.append(.scripts) }
        if !(app.keys ?? []).isEmpty { tabs.append(.data) }
        if !scripts.isEmpty || runs.last(appId: app.id) != nil { tabs.append(.runs) }
        return tabs
    }

    /// "会话 3", "脚本 2": counts where the design shows them.
    private func label(for tab: AppDetailTab) -> String {
        switch tab {
        case .sessions: return sessionCount > 0 ? "会话 \(sessionCount)" : tab.title
        case .scripts: return scripts.count > 0 ? "脚本 \(scripts.count)" : tab.title
        default: return tab.title
        }
    }

    private var sessionCount: Int {
        boxModel.boxData.sessions.filter { $0.appId == app.id }.count
    }

    private func cycleTab(by delta: Int) {
        guard let index = tabs.firstIndex(of: tabState.tab) else { return }
        tabState.tab = tabs[(index + delta + tabs.count) % tabs.count]
    }

    private var scripts: [RunScript] {
        AppDetailActions.scripts(of: app)
    }

    // MARK: - Saving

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

    // MARK: - Toolbar

    /// "官方订阅 · jd": where the app comes from and its id.
    private var subtitle: String {
        [catalog.groupNameByApp[app.id] ?? "", app.id].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var isFavorite: Bool {
        boxModel.boxData.usercfgs?.favapps.contains(app.id) ?? false
    }

    /// Running, or waiting its turn in a batch.
    private var isRunning: Bool {
        runs.isBusy(appId: app.id)
    }

    private var inspectorToggle: some View {
        Button {
            nav.showInspector.toggle()
        } label: {
            Label("检查器", systemImage: "sidebar.trailing")
        }
        .help(nav.showInspector ? "隐藏检查器 (⌥⌘I)" : "显示检查器 (⌥⌘I)")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The stack supplies 后退; 前进 reopens what 后退 left (⌘]).
        ToolbarItem(placement: .navigation) {
            Button {
                history.forward()
            } label: {
                Label("前进", systemImage: "chevron.forward")
            }
            .disabled(!history.canGoForward)
            .help("前进 (⌘])")
        }

        ToolbarItem(placement: .principal) {
            AppDetailTabPicker(state: tabState, tabs: tabs.map { ($0, label(for: $0)) })
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                _ = AppActions.toggleFavorite([app.id], boxModel: boxModel)
            } label: {
                Label(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "star.fill" : "star")
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.primary))
            }
            .help(isFavorite ? "取消收藏 (⌘D)" : "收藏 (⌘D)")

            if let url = AppActions.webURL(appID: app.id) {
                Button {
                    PlatformBridge.open(url)
                } label: {
                    Label("在网页端打开", systemImage: "globe")
                }
                .help("在网页端打开 (⌥⌘O)")
            }

            Menu {
                Button("拷贝应用 ID") {
                    AppActions.copyIDs([app.id])
                    toastManager.showToast(message: "已拷贝应用 ID：\(app.id)")
                }
                Button("拷贝数据 JSON", action: copyAppDatas)
                    .disabled((app.keys ?? []).isEmpty)
                Button("导入会话…") { showImportSession = true }
                Divider()
                Button("清除数据…", role: .destructive) { showClearConfirm = true }
                    .disabled((app.keys ?? []).isEmpty)
            } label: {
                Label("更多操作", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .help("更多操作")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                guard !isRunning else { return }
                AppServices.shared.run([app])
            } label: {
                RunButtonLabel(title: "运行", isRunning: isRunning, onAccentFill: true)
                    .labelStyle(.titleAndIcon)
            }
            .prominentAccentButton()
            .disabled(RunHistory.primaryScript(of: app) == nil)
            .help(isRunning ? "正在运行「\(app.name)」…" : "运行脚本 (⌘↩)")
        }

        if !nav.showInspector {
            ToolbarItem(placement: .primaryAction) {
                inspectorToggle
            }
        }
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

// MARK: - Tabs

/// The selected tab, shared by the picker, the page and the menu commands.
@MainActor
final class AppDetailTabState: ObservableObject {
    @Published var tab: AppDetailTab = .settings
}

private struct AppDetailTabPicker: View {
    @ObservedObject var state: AppDetailTabState
    let tabs: [(AppDetailTab, String)]

    var body: some View {
        Picker("页面", selection: $state.tab) {
            ForEach(tabs, id: \.0) { tab, label in
                Text(label).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // The theme tint would fill the selected segment; tabs keep the
        // system's neutral selection, as in the design.
        .tint(nil)
        .help("切换页面 (⌃⇥)")
    }
}

/// The page for the selected tab: one form for every tab, so switching swaps
/// its rows (cheap) rather than the whole scroll view (a new scroll view costs
/// two layout passes and makes the toolbar and inspector re-tile).
private struct AppDetailTabPage: View {
    @ObservedObject var state: AppDetailTabState
    let app: AppModel
    let drafts: SettingDrafts
    let scripts: [RunScript]
    let save: () -> Void
    let revert: () -> Void
    let showImport: () -> Void
    let clear: () -> Void

    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        AppDetailForm {
            switch state.tab {
            case .settings:
                AppSettingsSection(app: app, drafts: drafts, save: save, revert: revert)
            case .sessions:
                AppSessionsSection(app: app, showImport: showImport)
            case .scripts:
                AppScriptsSection(app: app, scripts: scripts)
            case .data:
                AppDataSection(app: app, clear: clear)
            case .runs:
                AppRunsSection(app: app)
            }
        }
        .scrollPosition($position)
        .onChange(of: state.tab) { position.scrollTo(edge: .top) }
    }
}

private struct AppSettingsSection: View {
    let app: AppModel
    @ObservedObject var drafts: SettingDrafts
    let save: () -> Void
    let revert: () -> Void

    @Environment(\.undoManager) private var undoManager
    @Environment(\.accentPalette) private var palette

    var body: some View {
        let hasChanges = drafts.hasChanges(in: app)
        Section {
            if let settings = app.settings, !settings.isEmpty {
                ForEach(settings) { setting in
                    SettingField(
                        setting: setting,
                        value: drafts.binding(for: setting, undoManager: undoManager),
                        changed: drafts.isChanged(setting)
                    )
                }
            } else {
                Text("这个应用没有可以修改的设置。")
                    .foregroundStyle(.secondary)
            }
        } header: {
            AppSectionHeader(app: app, title: "设置")
        } footer: {
            VStack {
                if hasChanges {
                    saveBar
                }
            }
            .animation(.default, value: hasChanges)
        }
    }

    /// Shown under the settings while edits are unsaved, as in the design.
    private var saveBar: some View {
        HStack(spacing: 10) {
            Text("\(drafts.changed(in: app).count) 项改动未保存")
                .foregroundStyle(.secondary)
            Spacer()
            Button("还原", action: revert)
                .help("还原未保存的改动")
            Button(action: save) {
                HStack(spacing: 6) {
                    Text("保存")
                    Text("⌘S").foregroundStyle(palette.onFillSecondary)
                }
            }
            .prominentAccentButton()
            .help("保存到 BoxJS (⌘S)")
        }
        .padding(.top, 6)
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
    @Published private var values: [String: JSONValue] = [:]
    private var originals: [String: JSONValue] = [:]
    private var seeded = false

    func seed(app: AppModel, datas: [String: JSONValue]) {
        guard !seeded else { return }
        seeded = true
        for setting in app.settings ?? [] {
            // A value saved since the app list was fetched is only in `datas` so far.
            let stored = datas[setting.id].flatMap { $0.isNull ? nil : $0 }
            values[setting.id] = stored ?? setting.val
        }
        originals = values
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
