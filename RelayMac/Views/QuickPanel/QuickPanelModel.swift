//
//  QuickPanelModel.swift
//  RelayMac
//
//  What the quick panel lists and does. It lives outside the view so the
//  panel's AppKit key handling (↑↓, ↩, ⌘↩, ⌘1–9, the actions' own shortcuts,
//  ⇥ to ask the AI 助手, esc) and the SwiftUI rows work from the same list.
//

import AppKit
import SwiftUI

/// A command offered next to the apps.
struct QuickAction: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    /// Answered while the panel is key, and shown as the row's hint.
    let shortcut: QuickShortcut?
    /// Extra search words; the title's pinyin is matched as well.
    let keywords: String
    let perform: @MainActor (QuickPanelModel) -> Void
}

struct QuickShortcut {
    enum Key: Equatable {
        case character(String)
        case returnKey
        case tab
    }

    let key: Key
    let modifiers: NSEvent.ModifierFlags
    let display: String

    func matches(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(Self.modifierMask) == modifiers else { return false }
        switch key {
        case .returnKey:
            return Self.isReturn(event)
        case .tab:
            return event.keyCode == 48
        case .character(let character):
            return event.charactersIgnoringModifiers?.lowercased() == character
        }
    }

    static let modifierMask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// Return or the keypad's Enter.
    static func isReturn(_ event: NSEvent) -> Bool {
        event.keyCode == 36 || event.keyCode == 76
    }
}

enum QuickPanelItem: Identifiable {
    case app(AppModel)
    case action(QuickAction)

    var id: String {
        switch self {
        case .app(let app): return "app:\(app.id)"
        case .action(let action): return "action:\(action.id)"
        }
    }
}

struct QuickPanelSection: Identifiable {
    let title: String
    let items: [QuickPanelItem]
    var id: String { title }
}

/// Sizes from the design board; the panel's height follows its rows.
enum QuickPanelMetrics {
    static let width: CGFloat = 620
    static let cornerRadius: CGFloat = 14
    static let searchHeight: CGFloat = 54
    static let footerHeight: CGFloat = 36
    static let headerHeight: CGFloat = 28
    static let rowHeight: CGFloat = 44
    static let listTopPadding: CGFloat = 6
    static let listBottomPadding: CGFloat = 8
    static let emptyHeight: CGFloat = 64
    static let maxListHeight: CGFloat = 470

    static func listHeight(for sections: [QuickPanelSection]) -> CGFloat {
        let rows = sections.reduce(0) { $0 + $1.items.count }
        let content = rows == 0
            ? emptyHeight
            : CGFloat(sections.count) * headerHeight + CGFloat(rows) * rowHeight
        return min(content + listTopPadding + listBottomPadding, maxListHeight)
    }

    /// Search row, separator, list, separator, footer.
    static func panelHeight(for sections: [QuickPanelSection]) -> CGFloat {
        searchHeight + 1 + listHeight(for: sections) + 1 + footerHeight
    }
}

@MainActor
final class QuickPanelModel: ObservableObject {
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = 0
            status = nil
            watchedRun = nil
        }
    }
    @Published var selection = 0
    /// Result of the last action, shown in the footer in place of the key hints.
    @Published private(set) var status: String?
    /// An app run from the panel; the footer follows its record in `RunHistory`.
    @Published private var watchedRun: WatchedRun?
    /// Bumped on every show so the field takes focus again.
    @Published private(set) var focusToken = 0
    /// Opened by the 询问 AI 助手 hotkey: the query is a question for the assistant.
    @Published private(set) var isAsking = false

    private struct WatchedRun {
        let appId: String
        let name: String
        let since: Date
    }

    private var lastMouseLocation: NSPoint?
    private var pinyinCache: [String: String] = [:]

    private var services: AppServices { .shared }

    func reset(asking: Bool = false) {
        query = ""
        selection = 0
        status = nil
        watchedRun = nil
        isAsking = asking
        // A pointer resting over the panel shouldn't take the selection.
        lastMouseLocation = NSEvent.mouseLocation
        focusToken += 1
    }

    // MARK: Lists

    var isConnected: Bool { ApiManager.shared.isApiUrlSet() }

    func sections() -> [QuickPanelSection] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if isAsking {
            return needle.isEmpty ? [] : [askSection]
        }
        let actions = availableActions
        if needle.isEmpty {
            var out: [QuickPanelSection] = []
            let favorites = self.favorites
            if !favorites.isEmpty {
                out.append(QuickPanelSection(title: "收藏", items: favorites.map(QuickPanelItem.app)))
            } else {
                let recent = recentApps.prefix(5)
                if !recent.isEmpty {
                    out.append(QuickPanelSection(title: "最近运行", items: recent.map(QuickPanelItem.app)))
                }
            }
            out.append(QuickPanelSection(title: "操作", items: actions.prefix(4).map(QuickPanelItem.action)))
            return out.filter { !$0.items.isEmpty }
        }
        let apps = matchingApps(needle).prefix(9)
        let matchedActions = actions.filter { matches(needle, in: [$0.title, $0.keywords, $0.id]) }
        return [
            QuickPanelSection(title: "应用", items: apps.map(QuickPanelItem.app)),
            QuickPanelSection(title: "操作", items: matchedActions.map(QuickPanelItem.action)),
            askSection
        ].filter { !$0.items.isEmpty }
    }

    /// "问 AI：「…」": the typed text as a question for the AI 助手 (⇥, or ↩ on the row).
    private var askSection: QuickPanelSection {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let action = QuickAction(
            id: Self.askActionID, title: "问 AI：「\(question)」", subtitle: "在 AI 助手里继续，会带上当前 BoxJS 的数据",
            symbol: "sparkles", shortcut: QuickShortcut(key: .tab, modifiers: [], display: "⇥"),
            keywords: "", perform: { $0.askAssistant() })
        return QuickPanelSection(title: "AI 助手", items: [.action(action)])
    }

    static let askActionID = "askAI"

    private func askAssistant() {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            status = "先输入问题，再按 ⇥ 交给 AI 助手"
            return
        }
        QuickPanelController.shared.hide()
        AssistantActions.ask(question)
    }

    var preferredHeight: CGFloat { QuickPanelMetrics.panelHeight(for: sections()) }

    private var favorites: [AppModel] {
        var seen = Set<String>()
        return (services.boxModel.boxData.usercfgs?.favapps ?? []).compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return services.catalog.appsByID[id]
        }
    }

    private var recentApps: [AppModel] {
        var seen = Set<String>()
        return RunHistory.shared.records.compactMap { record in
            guard let id = record.appId, seen.insert(id).inserted else { return nil }
            return services.catalog.appsByID[id]
        }
    }

    /// Names that start with the query first, then pinyin initials, then the rest.
    private func matchingApps(_ needle: String) -> [AppModel] {
        var seen = Set<String>()
        let scored: [(app: AppModel, score: Int)] = services.catalog.groups.flatMap(\.apps).compactMap { app in
            guard seen.insert(app.id).inserted else { return nil }
            let name = app.name.lowercased()
            if name.hasPrefix(needle) { return (app: app, score: 0) }
            let pinyin = pinyinKeys(app.name)
            if pinyin.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) { return (app: app, score: 1) }
            if name.contains(needle) || pinyin.contains(needle)
                || app.id.lowercased().contains(needle) || app.author.lowercased().contains(needle) {
                return (app: app, score: 2)
            }
            return nil
        }
        return scored.enumerated()
            .sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
            .map(\.element.app)
    }

    private func matches(_ needle: String, in fields: [String]) -> Bool {
        fields.contains { field in
            field.lowercased().contains(needle) || pinyinKeys(field).contains(needle)
        }
    }

    /// "京粉转链" → "jingfenzhuanlian jfzl", so Latin letters find Chinese names.
    private func pinyinKeys(_ text: String) -> String {
        if let cached = pinyinCache[text] { return cached }
        var keys = ""
        if text.unicodeScalars.contains(where: { !$0.isASCII }) {
            let latin = (text.applyingTransform(.toLatin, reverse: false) ?? text)
                .applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? ""
            let syllables = latin.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            keys = syllables.joined() + " " + String(syllables.compactMap(\.first))
        }
        pinyinCache[text] = keys
        return keys
    }

    // MARK: Actions

    /// The first four are listed when the field is empty; the rest come up when searched.
    var availableActions: [QuickAction] {
        let connected = isConnected
        let favoriteCount = favorites.count
        var actions: [QuickAction] = []
        if connected {
            actions.append(QuickAction(
                id: "runFavorites", title: "运行全部收藏",
                subtitle: favoriteCount > 0 ? "\(favoriteCount) 个收藏应用，依次运行" : "还没有收藏的应用",
                symbol: "play", shortcut: QuickShortcut(key: .returnKey, modifiers: [.command, .shift], display: "⇧⌘↩"),
                keywords: "run all favorites 签到", perform: { $0.runFavorites() }))
            actions.append(QuickAction(
                id: "backup", title: "新建备份", subtitle: "在 BoxJS 里保存一份全局备份",
                symbol: "archivebox", shortcut: QuickShortcut(key: .character("b"), modifiers: [.command, .shift], display: "⇧⌘B"),
                keywords: "backup", perform: { $0.createBackup() }))
            actions.append(QuickAction(
                id: "addSubscription", title: "添加订阅…", subtitle: "粘贴 BoxJS 订阅链接",
                symbol: "plus", shortcut: QuickShortcut(key: .character("n"), modifiers: .command, display: "⌘N"),
                keywords: "add subscription", perform: { $0.addSubscription() }))
        }
        actions.append(QuickAction(
            id: "window", title: "打开 Relay 窗口", subtitle: "回到上次的页面",
            symbol: "macwindow", shortcut: nil,
            keywords: "open window relay", perform: { $0.openWindow(nil) }))
        actions.append(QuickAction(
            id: "keyboardSettings", title: "键盘快捷键设置…", subtitle: "在设置里修改全局快捷键",
            symbol: "keyboard", shortcut: QuickShortcut(key: .character(","), modifiers: .command, display: "⌘,"),
            keywords: "settings preferences keyboard shortcut hotkey 设置", perform: { $0.showSettings() }))
        actions.append(QuickAction(
            id: "runs", title: "查看运行记录", subtitle: "Relay 运行过的脚本和结果",
            symbol: "waveform.path.ecg", shortcut: nil,
            keywords: "runs history log", perform: { $0.openWindow(.runs) }))
        if connected {
            actions.append(QuickAction(
                id: "reload", title: "重新载入 BoxJS", subtitle: "重新读取订阅、应用和数据",
                symbol: "arrow.clockwise", shortcut: QuickShortcut(key: .character("r"), modifiers: .command, display: "⌘R"),
                keywords: "reload refresh 刷新", perform: { $0.reload() }))
        }
        return actions
    }

    private func runFavorites() {
        let count = favorites.count
        guard count > 0 else {
            status = "还没有收藏的应用"
            return
        }
        watchedRun = nil
        services.runFavorites(trigger: .quickPanel)
        status = "正在依次运行 \(count) 个收藏应用，结果见运行记录"
    }

    private func createBackup() {
        let boxModel = services.boxModel
        let before = boxModel.boxData.globalbaks?.count ?? 0
        watchedRun = nil
        status = "正在新建备份…"
        Task { @MainActor in
            await boxModel.saveGlobalBak()
            let created = (boxModel.boxData.globalbaks?.count ?? 0) > before
            status = created ? "已新建备份" : "新建备份失败"
        }
    }

    private func reload() {
        watchedRun = nil
        status = "正在重新载入…"
        Task { @MainActor in
            await services.boxModel.fetchDataAsync()
            status = "已重新载入"
        }
    }

    private func addSubscription() {
        QuickPanelController.shared.hide()
        services.showMainWindow()
        services.nav.showAddSubscription = true
    }

    private func openWindow(_ item: SidebarItem?) {
        QuickPanelController.shared.hide()
        services.showMainWindow()
        if let item { services.nav.go(item) }
    }

    /// Through the app menu's 设置… item: the Settings scene has no public
    /// "open" call outside the SwiftUI scene graph this panel lives beside.
    private func showSettings() {
        QuickPanelController.shared.hide()
        // Settings keeps its pane in this default (`@AppStorage`), open or not.
        UserDefaults.standard.set(SettingsPane.keyboard.rawValue, forKey: SettingsPane.storageKey)
        NSApp.activate()
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
        else { return }
        menu.performActionForItem(at: index)
    }

    // MARK: Apps

    private func open(_ app: AppModel) {
        QuickPanelController.shared.hide()
        let nav = services.nav
        services.showMainWindow()
        nav.go(.allApps)
        nav.open(.app(id: app.id))
    }

    private func run(_ app: AppModel) {
        guard RunHistory.primaryScript(of: app) != nil else {
            watchedRun = nil
            status = "「\(app.name)」没有可运行的脚本"
            return
        }
        status = nil
        watchedRun = WatchedRun(appId: app.id, name: app.name, since: Date())
        services.run([app], trigger: .quickPanel)
    }

    /// The footer line: an action's result, or the app run from the panel.
    var footerStatus: String? {
        if let status { return status }
        guard let watched = watchedRun else { return nil }
        let record = RunHistory.shared.records.first { $0.appId == watched.appId && $0.startedAt >= watched.since }
        guard let record, !record.isRunning else { return "正在运行「\(watched.name)」…" }
        if record.failed {
            return "「\(watched.name)」运行失败" + (record.failureSummary.map { "：\($0)" } ?? "")
        }
        return "「\(watched.name)」运行完成"
    }

    // MARK: Selection and keys

    func activate(_ index: Int, run: Bool) {
        let items = sections().flatMap(\.items)
        guard items.indices.contains(index) else { return }
        selection = index
        switch items[index] {
        case .app(let app):
            run ? self.run(app) : open(app)
        case .action(let action):
            action.perform(self)
        }
    }

    /// The pointer moved over a row (not the list scrolling under a still pointer).
    func hover(_ index: Int) {
        let location = NSEvent.mouseLocation
        guard location != lastMouseLocation else { return }
        lastMouseLocation = location
        if selection != index { selection = index }
    }

    private func move(_ delta: Int) {
        let count = sections().reduce(0) { $0 + $1.items.count }
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    /// ⌘1…⌘9 run the nth app in the list.
    private func runApp(number: Int) {
        let apps = sections().flatMap(\.items).compactMap { item -> AppModel? in
            if case .app(let app) = item { return app }
            return nil
        }
        guard apps.indices.contains(number - 1) else { return }
        run(apps[number - 1])
    }

    /// `kVK_ANSI_1` … `kVK_ANSI_9`, by key position so other layouts work too.
    private static let digitKeyCodes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    /// Called by the panel for every key down outside text composition.
    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(QuickShortcut.modifierMask)
        let character = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if !modifiers.isEmpty, let action = availableActions.first(where: { $0.shortcut?.matches(event) == true }) {
            action.perform(self)
            return true
        }
        if modifiers.isEmpty, event.keyCode == 48 {
            askAssistant()
            return true
        }
        if modifiers == .command, let number = Self.digitKeyCodes[event.keyCode] {
            runApp(number: number)
            return true
        }
        if QuickShortcut.isReturn(event), modifiers == .command || modifiers.isEmpty {
            activate(selection, run: modifiers == .command)
            return true
        }
        let down = (modifiers.isEmpty && event.keyCode == 125) || (modifiers == .control && character == "n")
        let up = (modifiers.isEmpty && event.keyCode == 126) || (modifiers == .control && character == "p")
        if down || up {
            move(down ? 1 : -1)
            return true
        }
        if modifiers.isEmpty && event.keyCode == 53 {
            // esc clears the query first, then closes.
            if query.isEmpty {
                QuickPanelController.shared.hide()
            } else {
                query = ""
            }
            return true
        }
        return false
    }
}
