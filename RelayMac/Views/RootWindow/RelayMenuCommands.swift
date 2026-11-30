//
//  RelayMenuCommands.swift
//  RelayMac
//
//  The menu bar is the map of every shortcut (design board "菜单栏快捷键").
//  Page-specific commands act on whatever the focused page publishes through
//  `FocusedValues`; when nothing does, they are disabled, like any Mac app.
//  Bare-key list shortcuts (J/K, space) stay out of the menus: as menu key
//  equivalents they would swallow typing.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the app list or detail page offers the 应用 menu.
struct AppCommandContext {
    var apps: [AppModel]
    var open: (() -> Void)?
    var quickLook: (() -> Void)?
    /// 应用 › 切换会话 › 管理会话…: show the app's sessions. Without it the menu opens the app page.
    var manageSessions: (() -> Void)? = nil
    /// 应用 › 清除应用数据…: the page's own confirmation. Without it the menu asks with an alert.
    var clearData: (() -> Void)? = nil
}

/// Unsaved edits on an app page.
struct EditorCommandContext {
    var hasChanges: Bool
    var save: () -> Void
    var revert: () -> Void
    var nextTab: () -> Void
    var previousTab: () -> Void
}

/// The run list's error navigation.
struct RunsCommandContext {
    var nextFailure: () -> Void
}

extension FocusedValues {
    @Entry var appCommands: AppCommandContext?
    @Entry var editorCommands: EditorCommandContext?
    @Entry var runsCommands: RunsCommandContext?
}

struct RelayMenuCommands: Commands {
    @ObservedObject var boxModel: BoxJsViewModel
    @ObservedObject var apiManager: ApiManager
    @ObservedObject var nav: MacNavigator
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var history = NavigationHistory.shared
    @ObservedObject var runs = RunHistory.shared

    @FocusedValue(\.appCommands) private var appCommands
    @FocusedValue(\.editorCommands) private var editor
    @FocusedValue(\.runsCommands) private var runsCommands
    @FocusedValue(\.assistantComposer) private var assistantComposer
    @FocusedValue(\.assistantPanel) private var assistantPanel
    @Environment(\.openWindow) private var openWindow

    private var connected: Bool { apiManager.isApiUrlSet() }
    private var selectedApps: [AppModel] { appCommands?.apps ?? [] }

    var body: some Commands {
        fileCommands
        editCommands
        findCommands
        viewCommands
        goMenu
        appMenu
        helpCommands
    }

    // MARK: 文件

    /// The system's 关闭窗口 (⌘W) follows in its own group.
    private var fileCommands: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("添加订阅…") {
                AppServices.shared.showMainWindow()
                nav.showAddSubscription = true
            }
            .keyboardShortcut("n")
            .disabled(!connected)

            Button("导入 JSON…") { ImportActions.chooseAndImport() }
                .keyboardShortcut("o")
                .disabled(!connected)

            // Files for the AI 助手's next message, as Mail's 附加文件….
            Button("添加文件…") { assistantComposer?.attachFiles() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(assistantComposer == nil)

            Divider()

            Button("新建备份") {
                Task { @MainActor in
                    await boxModel.saveGlobalBak()
                    AppServices.shared.toast.showToast(message: "已创建备份")
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(!connected)

            Button("导出数据…") { MenuActions.exportData() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!connected)
        }
    }

    // MARK: 编辑

    /// Undo / redo (named by the page, e.g. 撤销修改设置), the pasteboard and Find are the system's.
    private var editCommands: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("拷贝应用 ID") {
                AppActions.copyIDs(selectedApps.map(\.id))
                AppServices.shared.toast.showToast(message: "已拷贝应用 ID")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(selectedApps.isEmpty)
        }
    }

    /// 查找 ⌘F, 查找下一个 ⌘G, 查找上一个 ⇧⌘G, flat in 编辑 as on the board. ⌘F goes
    /// to the focused view: a log's find bar, else the page's toolbar search field.
    private var findCommands: some Commands {
        CommandGroup(after: .textEditing) {
            Divider()
            Button("查找") { FindActions.find() }
                .keyboardShortcut("f")
            Button("查找下一个") { FindActions.perform(.nextMatch) }
                .keyboardShortcut("g")
            Button("查找上一个") { FindActions.perform(.previousMatch) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
    }

    // MARK: 显示

    /// After the system's 隐藏边栏 (⌃⌘S); 进入全屏幕 (⌃⌘F) stays last. The inspector
    /// item is ⌥⌘I as in Finder and Pages (SwiftUI's `InspectorCommands` uses ⌃⌘I).
    private var viewCommands: some Commands {
        CommandGroup(after: .sidebar) {
            Button(nav.showInspector ? "隐藏检查器" : "显示检查器") { nav.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(editor == nil)
            // The run detail's panel when a run is open, else the AI 助手 page.
            Button("AI 助手") {
                if let assistantPanel {
                    assistantPanel.toggle()
                } else {
                    go(.assistant)
                }
            }
            .keyboardShortcut("j")
            Divider()
            Button("重新载入") { boxModel.fetchData() }
                .keyboardShortcut("r")
                .disabled(!connected)
        }
    }

    // MARK: 前往

    private var goMenu: some Commands {
        CommandMenu("前往") {
            Button("收藏") { go(.favorites) }.keyboardShortcut("1")
            Button("全部应用") { go(.allApps) }.keyboardShortcut("2")
            Button("运行记录") { go(.runs) }.keyboardShortcut("3")
            Button("AI 助手") { go(.assistant) }.keyboardShortcut("4")
            Divider()
            Button("后退") { nav.back() }
                .keyboardShortcut("[")
                .disabled(nav.path.isEmpty)
            Button("前进") { history.forward() }
                .keyboardShortcut("]")
                .disabled(!history.canGoForward)
            Divider()
            Button("快速打开…") { QuickPanelController.shared.show(mode: .inApp) }
                .keyboardShortcut("k")
            Button("下一个错误") {
                if let runsCommands {
                    runsCommands.nextFailure()
                } else if let failure = runs.unresolvedFailuresToday.first {
                    AppServices.shared.showMainWindow()
                    nav.go(.runs)
                    nav.open(.run(id: failure.id))
                }
            }
            .keyboardShortcut("'")
            .disabled(runsCommands == nil && runs.unresolvedFailuresToday.isEmpty)
        }
    }

    // MARK: 应用

    private var appMenu: some Commands {
        CommandMenu("应用") {
            // ↩ / double-click open in the list itself: a bare ↩ key equivalent would eat Return in every field.
            Button("打开") { appCommands?.open?() }
                .disabled(appCommands?.open == nil)
            Button("快速查看") { appCommands?.quickLook?() }
                .keyboardShortcut("y")
                .disabled(appCommands?.quickLook == nil)
            Button(selectedApps.count > 1 ? "运行 \(selectedApps.count) 个签到脚本" : "运行签到") {
                AppServices.shared.run(selectedApps)
            }
            .keyboardShortcut(.return)
            .disabled(selectedApps.isEmpty)
            Button("运行全部签到") { AppServices.shared.runFavorites() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!connected)

            Divider()

            Button(allFavorite ? "取消收藏" : "收藏") {
                _ = AppActions.toggleFavorite(selectedApps.map(\.id), boxModel: boxModel)
            }
            .keyboardShortcut("d")
            .disabled(selectedApps.isEmpty)
            sessionMenu
            Button("下一个标签页") { editor?.nextTab() }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(editor == nil)
            Button("上一个标签页") { editor?.previousTab() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(editor == nil)

            Divider()

            Button("保存改动") { editor?.save() }
                .keyboardShortcut("s")
                .disabled(editor?.hasChanges != true)
            Button("在网页端打开") {
                if let app = selectedApps.first, let url = AppActions.webURL(appID: app.id) {
                    PlatformBridge.open(url)
                }
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(selectedApps.count != 1)

            Divider()

            Button("清除应用数据…", action: clearAppData)
                .keyboardShortcut(.delete)
                .disabled(clearTarget == nil)
        }
    }

    /// The selected app's sessions, ⌃1…⌃9 where macOS doesn't use them (Mission Control's
    /// 切换到桌面 N when switched on).
    private var sessionMenu: some View {
        let app = selectedApps.count == 1 ? selectedApps.first : nil
        let sessions = app.map { app in boxModel.boxData.sessions.filter { $0.appId == app.id } } ?? []
        let current = app.flatMap { boxModel.boxData.curSessions?[$0.id] }
        return Menu("切换会话") {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                Toggle(session.name, isOn: Binding(
                    get: { session.id == current },
                    set: { on in if on { use(session) } }
                ))
                .modifier(SessionShortcut(index: index))
            }
            if sessions.isEmpty {
                Button("还没有保存的会话") {}
                    .disabled(true)
            }
            Divider()
            Button("管理会话…") {
                if let manage = appCommands?.manageSessions {
                    manage()
                } else if let app {
                    AppServices.shared.showMainWindow()
                    nav.open(.app(id: app.id))
                }
            }
        }
        .disabled(app == nil)
    }

    // MARK: 帮助

    private var helpCommands: some Commands {
        CommandGroup(replacing: .help) {
            Button("Relay 帮助") { MenuActions.openWeb("https://github.com/gideonsenku/Relay#readme") }
            Button("键盘快捷键") { openWindow(id: "shortcuts") }
                .keyboardShortcut("/")
            Divider()
            Button("反馈问题…") { MenuActions.openWeb("https://github.com/gideonsenku/Relay/issues/new") }
        }
    }

    // MARK: Actions

    private var allFavorite: Bool {
        let favs = boxModel.boxData.usercfgs?.favapps ?? []
        return !selectedApps.isEmpty && selectedApps.allSatisfy { favs.contains($0.id) }
    }

    private func go(_ item: SidebarItem) {
        AppServices.shared.showMainWindow()
        nav.go(item)
    }

    /// The same two calls as the 会话 tab: apply the snapshot, then mark it current.
    private func use(_ session: Session) {
        boxModel.useAppSession(sessionId: session.id, appId: session.appId)
        boxModel.linkAppSession(sessionId: session.id, appId: session.appId)
        AppServices.shared.toast.showToast(message: "已切换到「\(session.name)」")
    }

    /// One selected app that has data keys.
    private var clearTarget: AppModel? {
        guard selectedApps.count == 1, let app = selectedApps.first, !(app.keys ?? []).isEmpty else { return nil }
        return app
    }

    private func clearAppData() {
        // In a text field ⌘⌫ deletes to the start of the line, as in every other app.
        if NSApp.keyWindow?.firstResponder is NSText {
            NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
            return
        }
        if let clear = appCommands?.clearData {
            clear()
        } else if let app = clearTarget {
            MenuActions.confirmClear(app, boxModel: boxModel)
        }
    }
}

/// ⌃1…⌃9 on the first nine sessions, skipped when macOS has that combination switched on.
private struct SessionShortcut: ViewModifier {
    let index: Int

    private static let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    func body(content: Content) -> some View {
        if index < Self.digitKeys.count,
           !HotKeyCenter.isSymbolicHotKey(HotKeyCombo(keyCode: UInt32(Self.digitKeys[index]), modifiers: UInt32(controlKey))) {
            content.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .control)
        } else {
            content
        }
    }
}

/// 查找 without SwiftUI's `TextEditingCommands` (which also brings spelling,
/// substitutions and speech menus the board leaves out).
@MainActor
enum FindActions {
    /// ⌘F: the focused log's find bar; else the toolbar search field (list pages);
    /// else the window's log view, focused first.
    static func find(in window: NSWindow? = nil) {
        // Default arguments are evaluated outside the main actor, so the key window is read here.
        guard let window = window ?? NSApp.keyWindow else { return NSSound.beep() }
        if let textView = focusedFindableText(in: window) {
            send(.showFindInterface, to: textView)
        } else if let field = toolbarSearchField(in: window) {
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        } else if let textView = firstFindableText(in: window.contentView?.superview) {
            window.makeFirstResponder(textView)
            send(.showFindInterface, to: textView)
        } else {
            NSSound.beep()
        }
    }

    /// ⌘G / ⇧⌘G in the log being searched.
    static func perform(_ action: NSTextFinder.Action, in window: NSWindow? = nil) {
        guard let window = window ?? NSApp.keyWindow,
              let textView = focusedFindableText(in: window) ?? firstFindableText(in: window.contentView?.superview)
        else { return NSSound.beep() }
        send(action, to: textView)
    }

    private static func send(_ action: NSTextFinder.Action, to textView: NSTextView) {
        // NSTextFinder reads the action from the sender's tag, as from the standard Find menu.
        let item = NSMenuItem()
        item.tag = action.rawValue
        textView.performTextFinderAction(item)
    }

    private static func focusedFindableText(in window: NSWindow) -> NSTextView? {
        var responder = window.firstResponder
        while let current = responder {
            if let textView = current as? NSTextView, !textView.isFieldEditor, textView.usesFindBar {
                return textView
            }
            responder = current.nextResponder
        }
        return nil
    }

    private static func firstFindableText(in view: NSView?) -> NSTextView? {
        guard let view, !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let textView = view as? NSTextView, !textView.isFieldEditor, textView.usesFindBar { return textView }
        for sub in view.subviews {
            if let found = firstFindableText(in: sub) { return found }
        }
        return nil
    }

    private static func toolbarSearchField(in window: NSWindow) -> NSSearchField? {
        for item in window.toolbar?.items ?? [] {
            if let search = item as? NSSearchToolbarItem { return search.searchField }
            if let field = item.view as? NSSearchField { return field }
        }
        return nil
    }
}

/// Menu actions with no page behind them.
@MainActor
enum MenuActions {
    static func openWeb(_ string: String) {
        if let url = URL(string: string) { PlatformBridge.open(url) }
    }

    /// 文件 › 导出数据…: everything BoxJS holds, in the shape of a BoxJS global
    /// backup, so 导入 JSON… (here, on iPhone or in the web UI) reads it back.
    static func exportData() {
        let toast = AppServices.shared.toast
        Task { @MainActor in
            toast.showLoading(message: "正在读取 BoxJS 数据…")
            let raw: JSONValue? = try? await NetworkProvider.request(.getBoxData)
            toast.hideLoading()
            guard case .object(let box)? = raw else {
                toast.showToast(message: "没能读取 BoxJS 数据")
                return
            }
            let text = await Task.detached(priority: .userInitiated) { backupPayload(box).prettyJSONText }.value
            let day = Date().formatted(.iso8601.year().month().day())
            save(text, suggestedName: "BoxJS 数据 \(day).json")
        }
    }

    /// What BoxJS's own `apiSaveGlobalBak` stores: user config, sessions, current
    /// sessions, subscription caches, then every app's data keys.
    nonisolated static func backupPayload(_ box: [String: JSONValue]) -> JSONValue {
        var bak: [String: JSONValue] = [
            "chavy_boxjs_userCfgs": box["usercfgs"] ?? .object([:]),
            "chavy_boxjs_sessions": box["sessions"] ?? .array([]),
            "chavy_boxjs_cur_sessions": box["curSessions"] ?? .object([:]),
            "chavy_boxjs_app_subCaches": box["appSubCaches"] ?? .object([:])
        ]
        if case .object(let datas)? = box["datas"] {
            bak.merge(datas) { _, data in data }
        }
        return .object(bak)
    }

    private static func save(_ text: String, suggestedName: String) {
        let toast = AppServices.shared.toast
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.message = "导出的文件和 BoxJS 全局备份格式相同，可以用「导入 JSON…」恢复"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            toast.showToast(message: "已导出")
        } catch {
            toast.showToast(message: "导出失败：\(error.localizedDescription)")
        }
    }

    /// 清除应用数据… from a page that has no confirmation of its own.
    static func confirmClear(_ app: AppModel, boxModel: BoxJsViewModel) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "清除「\(app.name)」的全部数据？"
        alert.informativeText = "会把这个应用的 \(app.keys?.count ?? 0) 个键写成空值。删掉的数据无法恢复，可以先保存为会话。"
        let clear = alert.addButton(withTitle: "清除")
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            boxModel.clearAppDatas(app: app)
            AppServices.shared.toast.showToast(message: "已清除")
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }
}
