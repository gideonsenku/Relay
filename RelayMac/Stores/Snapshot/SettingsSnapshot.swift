//
//  SettingsSnapshot.swift
//  RelayMac
//
//  DEBUG only: the `settings` step of `SnapshotDriver`. Opens Settings on the
//  键盘 pane through the app menu's 设置… item (the SwiftUI Settings scene has
//  no public "open" call outside a view), writes `settings<suffix>.png`, and
//  dumps the menu bar to `menus<suffix>.txt`, since menus can't be captured as
//  images. Reads only: no shortcut is recorded or changed.
//

#if DEBUG
import AppKit

extension SnapshotDriver {
    /// Shows the Settings window (keyboard pane) and writes `settings<suffix>.png` with `snapshot(_:to:)`.
    static func snapshotSettings(into folder: URL, suffix: String) async {
        dumpMenus(to: folder.appendingPathComponent("menus\(suffix).txt"))
        await checkFind(into: folder.appendingPathComponent("find\(suffix).txt"))

        // Select the pane the way a click would, and put the user's last pane back afterwards.
        let defaults = UserDefaults.standard
        let previousPane = defaults.string(forKey: SettingsPane.storageKey)
        // `-RelaySnapshotSettingsPane general` picks another pane (default 键盘).
        let pane = defaults.string(forKey: "RelaySnapshotSettingsPane").flatMap(SettingsPane.init(rawValue:)) ?? .keyboard
        defaults.set(pane.rawValue, forKey: SettingsPane.storageKey)
        defer {
            if let previousPane {
                defaults.set(previousPane, forKey: SettingsPane.storageKey)
            } else {
                defaults.removeObject(forKey: SettingsPane.storageKey)
            }
        }

        guard let (menu, index) = settingsMenuItem() else { return }
        NSApp.activate()
        menu.performActionForItem(at: index)

        var window: NSWindow?
        for _ in 0..<20 where window == nil {
            try? await Task.sleep(for: .milliseconds(250))
            window = NSApp.windows.first { $0.isVisible && isSettingsWindow($0) }
        }
        guard let window else { return }
        try? await Task.sleep(for: .seconds(2))
        snapshot(window, to: folder.appendingPathComponent("settings\(suffix).png"))
        if wants("focus"), focusFirstField(in: window) {
            try? await Task.sleep(for: .seconds(1))
            snapshot(window, to: folder.appendingPathComponent("settings-focus\(suffix).png"))
        }
        if let recording = HotKeyRecording.current {
            recording.debugShowBoardState()
            try? await Task.sleep(for: .seconds(1))
            snapshot(window, to: folder.appendingPathComponent("settings-recording\(suffix).png"))
            recording.debugReset()
        }
        window.close()

        // `-RelaySnapshotQuitTest YES`: does Relay keep running (menu bar item,
        // global shortcuts) once the main window is closed?
        if UserDefaults.standard.bool(forKey: "RelaySnapshotQuitTest") {
            mainWindow?.performClose(nil)
            try? await Task.sleep(for: .seconds(3))
            // With the menu bar item, a closed window leaves Relay out of the Dock.
            let closed = NSApp.activationPolicy() == .accessory ? "menu bar only" : "still in the Dock"
            AppServices.shared.showMainWindow()
            try? await Task.sleep(for: .seconds(1))
            let reopened = NSApp.activationPolicy() == .regular ? "back in the Dock" : "not back in the Dock"
            try? "still running after closing the main window: \(closed); reopened: \(reopened)".write(
                to: folder.appendingPathComponent("quit-test.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// Where 编辑 › 查找 (⌘F) lands: the apps list's search field, and a run log's find bar.
    private static func checkFind(into url: URL) async {
        var lines: [String] = []
        let nav = AppServices.shared.nav
        NSApp.activate()
        mainWindow?.makeKeyAndOrderFront(nil)
        nav.go(.allApps)
        try? await Task.sleep(for: .seconds(2))
        if let window = mainWindow {
            FindActions.find(in: window)
            try? await Task.sleep(for: .milliseconds(500))
            let editor = window.firstResponder as? NSTextView
            let owner = editor.flatMap { $0.isFieldEditor ? $0.delegate as? NSSearchField : nil }
            lines.append("apps list: first responder \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") search field focused=\(owner != nil)")
            window.makeFirstResponder(nil)
        }
        if let record = RunHistory.shared.records.first {
            nav.go(.runs)
            nav.open(.run(id: record.id))
            try? await Task.sleep(for: .seconds(2))
            mainWindow?.makeFirstResponder(nil)
            FindActions.find(in: mainWindow)
            try? await Task.sleep(for: .milliseconds(500))
            let textView = mainWindow?.firstResponder as? NSTextView
            lines.append("run log: first responder \(mainWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") find bar visible=\(textView?.enclosingScrollView?.isFindBarVisible == true)")
            FindActions.perform(.nextMatch, in: mainWindow)
            nav.go(.runs)
        } else {
            lines.append("run log: no run records")
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static func settingsMenuItem() -> (NSMenu, Int)? {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return nil }
        guard let index = appMenu.items.firstIndex(where: {
            $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command
        }) else { return nil }
        return (appMenu, index)
    }

    private static func isSettingsWindow(_ window: NSWindow) -> Bool {
        if window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true { return true }
        return SettingsPane.allCases.contains { $0.title == window.title }
    }

    /// The whole menu bar as text: title, shortcut, disabled state, submenus indented.
    private static func dumpMenus(to url: URL) {
        var lines: [String] = []
        func shortcut(_ item: NSMenuItem) -> String {
            guard !item.keyEquivalent.isEmpty else { return "" }
            let mask = item.keyEquivalentModifierMask
            var s = ""
            if mask.contains(.control) { s += "⌃" }
            if mask.contains(.option) { s += "⌥" }
            if mask.contains(.shift) { s += "⇧" }
            if mask.contains(.command) { s += "⌘" }
            let key: String
            switch item.keyEquivalent {
            case "\r": key = "↩"
            case "\t": key = "⇥"
            case "\u{8}", "\u{7f}": key = "⌫"
            case " ": key = "Space"
            case "\u{1b}": key = "⎋"
            default: key = item.keyEquivalent.uppercased()
            }
            return s + key
        }
        func visit(_ menu: NSMenu, depth: Int) {
            menu.update()
            for item in menu.items {
                let pad = String(repeating: "    ", count: depth)
                if item.isSeparatorItem {
                    lines.append(pad + "—")
                    continue
                }
                if item.isHidden { continue }
                var line = pad + item.title
                let keys = shortcut(item)
                if !keys.isEmpty { line += "\t" + keys }
                if !item.isEnabled { line += "\t(disabled)" }
                lines.append(line)
                if let sub = item.submenu, depth < 2 { visit(sub, depth: depth + 1) }
            }
        }
        for top in NSApp.mainMenu?.items ?? [] {
            lines.append("[\(top.title)]")
            if let sub = top.submenu { visit(sub, depth: 1) }
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
