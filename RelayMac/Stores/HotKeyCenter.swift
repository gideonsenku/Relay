//
//  HotKeyCenter.swift
//  RelayMac
//
//  System-wide shortcuts through Carbon's RegisterEventHotKey, which needs no
//  Accessibility permission: the fixed actions (quick panel, the main window,
//  asking the AI 助手, run all favorites) plus one per app the user binds in Settings › 键盘 ›
//  脚本快捷键. A combination another app already registered fails with
//  `eventHotKeyExistsErr`; one macOS itself uses (Spotlight, input sources,
//  screenshots, Quit…) is found in a table of standard shortcuts and the
//  symbolic hotkey table. Either way the recorder reports the conflict instead
//  of silently not firing.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI
import UserNotifications

struct HotKeyCombo: Codable, Equatable, Hashable {
    /// Virtual key code (`kVK_*`).
    var keyCode: UInt32
    /// Carbon modifier mask (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`).
    var modifiers: UInt32

    static let quickPanelDefault = HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
    static let showWindowDefault = HotKeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(controlKey | optionKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// `nil` without at least one of ⌘ ⌥ ⌃: a bare key can't be global.
    init?(event: NSEvent) {
        let mods = Self.carbonModifiers(event.modifierFlags)
        guard mods & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: mods)
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        return mods
    }

    /// ⌃⌥⇧⌘ in Apple's order.
    static func symbols(_ modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    var display: String {
        Self.symbols(modifiers) + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default:
            return characterForKeyCode(code)?.uppercased() ?? "#\(code)"
        }
    }

    /// The character the current keyboard layout puts on a key.
    private static func characterForKeyCode(_ code: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }
}

/// An app whose script a global shortcut runs in the background.
struct ScriptHotKey: Codable, Equatable, Identifiable {
    let appID: String
    var combo: HotKeyCombo?

    var id: String { appID }
}

/// Anything a global shortcut can be bound to.
enum HotKeyTarget: Hashable {
    case action(HotKeyCenter.Action)
    case script(appID: String)
}

@MainActor
final class HotKeyCenter: ObservableObject {
    static let shared = HotKeyCenter()

    enum Action: String, CaseIterable, Identifiable {
        case quickPanel
        case showWindow
        case askAssistant
        case runFavorites

        var id: String { rawValue }

        var title: String {
            switch self {
            case .quickPanel: return "打开快速面板"
            case .showWindow: return "显示 Relay 窗口"
            case .askAssistant: return "询问 AI 助手"
            case .runFavorites: return "运行全部签到"
            }
        }

        var detail: String {
            switch self {
            case .quickPanel: return "搜索应用、运行脚本、问 AI"
            case .showWindow: return "Relay 已在前台时再按一次会隐藏窗口"
            case .askAssistant: return "打开快速面板并直接进入 AI 对话"
            case .runFavorites: return "在后台依次运行收藏应用的签到脚本"
            }
        }

        var defaultCombo: HotKeyCombo? {
            switch self {
            case .quickPanel: return .quickPanelDefault
            case .showWindow: return .showWindowDefault
            case .askAssistant, .runFavorites: return nil
            }
        }
    }

    @Published private(set) var combos: [Action: HotKeyCombo] = [:]
    /// Apps bound in 脚本快捷键, in the order they were added.
    @Published private(set) var scripts: [ScriptHotKey] = []
    /// Why a shortcut is not active (another app holds it), shown under its recorder.
    @Published private(set) var issues: [HotKeyTarget: String] = [:]

    /// Why an action's shortcut is not active.
    var problems: [Action: String] {
        var out: [Action: String] = [:]
        for (target, text) in issues {
            if case .action(let action) = target { out[action] = text }
        }
        return out
    }

    private var refs: [HotKeyTarget: EventHotKeyRef] = [:]
    private var carbonIDs: [HotKeyTarget: UInt32] = [:]
    private var nextScriptID: UInt32 = 1000
    private var handler: EventHandlerRef?
    private let signature: OSType = 0x524C_4159 // "RLAY"
    private static let scriptsKey = "hotkey.scripts"

    private init() {
        for action in Action.allCases {
            let key = Self.defaultsKey(action)
            if let data = UserDefaults.standard.data(forKey: key) {
                if let combo = try? JSONDecoder().decode(HotKeyCombo.self, from: data) {
                    combos[action] = combo
                }
                // Stored but undecodable (or an explicit "none"): leave it off.
            } else if let combo = action.defaultCombo {
                combos[action] = combo
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.scriptsKey),
           let stored = try? JSONDecoder().decode([ScriptHotKey].self, from: data) {
            scripts = stored
        }
    }

    /// Registers every shortcut, and shows the menu bar item that tells the user
    /// Relay is running for them (unless switched off in Settings › 键盘).
    func start() {
        installHandler()
        for target in allTargets { register(target) }
        MenuBarItem.shared.start()
    }

    var allTargets: [HotKeyTarget] {
        Action.allCases.map { .action($0) } + scripts.map { .script(appID: $0.appID) }
    }

    // MARK: Reading

    func combo(for target: HotKeyTarget) -> HotKeyCombo? {
        switch target {
        case .action(let action): return combos[action]
        case .script(let appID): return scripts.first { $0.appID == appID }?.combo
        }
    }

    /// What the settings and conflict messages call a target.
    func title(for target: HotKeyTarget) -> String {
        switch target {
        case .action(let action): return action.title
        case .script(let appID): return AppServices.shared.catalog.appsByID[appID]?.name ?? appID
        }
    }

    /// Why `combo` can't be used for `target`, or `nil` when it can. Changes nothing.
    func conflict(_ combo: HotKeyCombo, for target: HotKeyTarget) -> String? {
        if let other = allTargets.first(where: { $0 != target && self.combo(for: $0) == combo }) {
            return "\(combo.display) 已用于「\(title(for: other))」"
        }
        return Self.systemConflict(combo)
    }

    // MARK: Changing

    /// Sets (or clears, with `nil`) an action's shortcut. Returns the conflict if
    /// the combination can't be used; the previous shortcut then stays.
    @discardableResult
    func set(_ combo: HotKeyCombo?, for action: Action) -> String? {
        set(combo, for: .action(action))
    }

    @discardableResult
    func set(_ combo: HotKeyCombo?, for target: HotKeyTarget) -> String? {
        if let combo, let conflict = conflict(combo, for: target) {
            return conflict
        }
        let previous = self.combo(for: target)
        unregister(target)
        store(combo, for: target)
        issues[target] = nil
        if combo != nil {
            register(target)
            if let problem = issues[target] {
                // Taken by another app: put the old one back.
                store(previous, for: target)
                issues[target] = nil
                register(target)
                persist(target)
                return problem
            }
        }
        persist(target)
        return nil
    }

    func resetToDefault(_ action: Action) {
        set(action.defaultCombo, for: action)
    }

    /// 恢复默认: the fixed actions go back to their defaults. Script shortcuts are
    /// the user's own and stay.
    func resetActionsToDefaults() {
        for action in Action.allCases {
            unregister(.action(action))
            combos[action] = action.defaultCombo
            issues[.action(action)] = nil
            register(.action(action))
            persist(.action(action))
        }
    }

    /// Adds an app to 脚本快捷键 without a shortcut yet (the recorder starts next).
    func addScript(appID: String) {
        guard !scripts.contains(where: { $0.appID == appID }) else { return }
        scripts.append(ScriptHotKey(appID: appID, combo: nil))
        persistScripts()
        Self.requestNotificationPermission()
    }

    func removeScript(appID: String) {
        let target = HotKeyTarget.script(appID: appID)
        unregister(target)
        issues[target] = nil
        scripts.removeAll { $0.appID == appID }
        persistScripts()
    }

    private func store(_ combo: HotKeyCombo?, for target: HotKeyTarget) {
        switch target {
        case .action(let action):
            combos[action] = combo
        case .script(let appID):
            if let index = scripts.firstIndex(where: { $0.appID == appID }) {
                scripts[index].combo = combo
            } else {
                scripts.append(ScriptHotKey(appID: appID, combo: combo))
            }
        }
    }

    // MARK: Carbon

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    private func carbonID(for target: HotKeyTarget) -> UInt32 {
        if let id = carbonIDs[target] { return id }
        let id: UInt32
        switch target {
        case .action(let action):
            id = UInt32(Action.allCases.firstIndex(of: action)! + 1)
        case .script:
            id = nextScriptID
            nextScriptID += 1
        }
        carbonIDs[target] = id
        return id
    }

    private func register(_ target: HotKeyTarget) {
        guard let combo = combo(for: target) else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: carbonID(for: target))
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[target] = ref
            issues[target] = nil
        } else if status == OSStatus(eventHotKeyExistsErr) {
            issues[target] = "\(combo.display) 已被其他应用占用，换一个吧"
        } else {
            issues[target] = "无法注册 \(combo.display)（\(status)）"
        }
    }

    private func unregister(_ target: HotKeyTarget) {
        if let ref = refs.removeValue(forKey: target) {
            UnregisterEventHotKey(ref)
        }
    }

    private func fire(_ id: UInt32) {
        guard let target = carbonIDs.first(where: { $0.value == id })?.key else { return }
        switch target {
        case .action(.quickPanel):
            QuickPanelController.shared.toggle()
        case .action(.showWindow):
            toggleMainWindow()
        case .action(.askAssistant):
            QuickPanelController.shared.toggle(asking: true)
        case .action(.runFavorites):
            AppServices.shared.runFavorites(trigger: .hotkey)
        case .script(let appID):
            runScript(appID: appID)
        }
    }

    /// Brings the main window forward; when Relay is already in front with it, hides Relay.
    private func toggleMainWindow() {
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(AppServices.mainWindowID) == true }
        if NSApp.isActive, let window, window.isVisible, !window.isMiniaturized, window.isKeyWindow {
            NSApp.hide(nil)
        } else {
            NSApp.unhide(nil)
            AppServices.shared.showMainWindow()
        }
    }

    /// Runs the app's script without bringing Relay forward and reports through a notification.
    private func runScript(appID: String) {
        Task { @MainActor in
            let services = AppServices.shared
            if services.catalog.appsByID[appID] == nil, ApiManager.shared.isApiUrlSet() {
                await services.boxModel.fetchDataAsync()
            }
            guard let app = services.catalog.appsByID[appID] else {
                Self.notify(title: "Relay", body: "找不到快捷键对应的应用，可能已从订阅里移除")
                return
            }
            guard !RunHistory.shared.isBusy(appId: appID) else { return }
            guard let record = await RunHistory.shared.run(app: app, trigger: .hotkey) else {
                Self.notify(title: app.name, body: "这个应用没有可运行的脚本")
                return
            }
            Self.notify(title: app.name, body: record.failed
                        ? "运行失败：\(record.failureSummary ?? "没有返回错误信息")"
                        : "运行完成，用时 \(record.durationText)")
            // Scripts write their results into BoxJS data.
            services.boxModel.fetchData()
        }
    }

    // MARK: Notifications

    static func requestNotificationPermission() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    private static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            try? await center.add(request)
        }
    }

    // MARK: Storage

    private func persist(_ target: HotKeyTarget) {
        switch target {
        case .action(let action):
            let key = Self.defaultsKey(action)
            if let combo = combos[action], let data = try? JSONEncoder().encode(combo) {
                UserDefaults.standard.set(data, forKey: key)
            } else {
                // An empty payload records "no shortcut" so the default doesn't come back.
                UserDefaults.standard.set(Data(), forKey: key)
            }
        case .script:
            persistScripts()
        }
    }

    private func persistScripts() {
        if let data = try? JSONEncoder().encode(scripts) {
            UserDefaults.standard.set(data, forKey: Self.scriptsKey)
        }
    }

    private static func defaultsKey(_ action: Action) -> String { "hotkey.\(action.rawValue)" }

    // MARK: Conflicts

    /// Standard shortcuts every Mac user relies on, with the name macOS gives them.
    /// A global shortcut takes the key away from every app, so these are refused
    /// even when System Settings has them switched off.
    private static let standardShortcuts: [HotKeyCombo: String] = {
        let cmd = UInt32(cmdKey), opt = UInt32(optionKey), ctrl = UInt32(controlKey), shift = UInt32(shiftKey)
        func combo(_ key: Int, _ mods: UInt32) -> HotKeyCombo { HotKeyCombo(keyCode: UInt32(key), modifiers: mods) }
        return [
            combo(kVK_Space, cmd): "聚焦（Spotlight）",
            combo(kVK_Space, ctrl): "选择上一个输入法",
            combo(kVK_Space, ctrl | opt): "选择输入法菜单中的下一个输入法",
            combo(kVK_Space, cmd | opt): "显示“访达”搜索窗口",
            combo(kVK_Space, cmd | ctrl): "表情与符号",
            combo(kVK_ANSI_3, cmd | shift): "截屏",
            combo(kVK_ANSI_4, cmd | shift): "截取所选部分",
            combo(kVK_ANSI_5, cmd | shift): "截屏和录屏",
            combo(kVK_Tab, cmd): "切换应用",
            combo(kVK_ANSI_Q, cmd): "退出应用",
            combo(kVK_ANSI_H, cmd): "隐藏应用",
            combo(kVK_ANSI_W, cmd): "关闭窗口",
            combo(kVK_ANSI_H, cmd | opt): "隐藏其他",
            combo(kVK_ANSI_F, cmd | ctrl): "进入全屏幕",
            combo(kVK_ANSI_Q, cmd | ctrl): "锁定屏幕",
            combo(kVK_Escape, cmd | opt): "强制退出",
            combo(kVK_Tab, ctrl): "切换标签页",
            combo(kVK_Tab, ctrl | shift): "切换标签页"
        ]
    }()

    /// Why macOS keeps `combo` for itself, or `nil`.
    static func systemConflict(_ combo: HotKeyCombo) -> String? {
        if let name = standardShortcuts[combo] {
            return "\(combo.display) 已被系统用于「\(name)」，换一个吧"
        }
        // ⌘ (with or without ⇧) is every app's own shortcut space.
        if combo.modifiers & UInt32(optionKey | controlKey) == 0 {
            return "只带 ⌘ 的组合会盖住所有应用里的同名快捷键，再加上 ⌃ 或 ⌥ 吧"
        }
        if isSymbolicHotKey(combo) {
            return "\(combo.display) 已被系统使用，可在「系统设置 › 键盘 › 键盘快捷键」里查看，换一个吧"
        }
        return nil
    }

    /// Whether System Settings › Keyboard › Shortcuts has `combo` switched on
    /// (Mission Control, input sources, screenshots…). Read at most every few seconds.
    static func isSymbolicHotKey(_ combo: HotKeyCombo) -> Bool {
        let relevant = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        return symbolicHotKeys().contains { $0.keyCode == combo.keyCode && $0.modifiers & relevant == combo.modifiers & relevant }
    }

    private static var symbolicCache: (read: Date, combos: [HotKeyCombo])?

    private static func symbolicHotKeys() -> [HotKeyCombo] {
        if let cache = symbolicCache, Date().timeIntervalSince(cache.read) < 5 { return cache.combos }
        var combos: [HotKeyCombo] = []
        var unmanaged: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&unmanaged) == noErr, let list = unmanaged?.takeRetainedValue() as? [[String: Any]] {
            for entry in list {
                guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                      let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                      let mods = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value else { continue }
                combos.append(HotKeyCombo(keyCode: code, modifiers: mods))
            }
        }
        symbolicCache = (Date(), combos)
        return combos
    }
}
