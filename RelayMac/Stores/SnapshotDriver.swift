//
//  SnapshotDriver.swift
//  RelayMac
//
//  DEBUG only: `-RelaySnapshotDir <folder>` walks the main pages once data has
//  loaded and writes each window to a PNG, so layout can be checked without
//  Screen Recording permission. Does nothing in Release builds.
//  `-RelaySnapshotOnly apps,app,…` limits the run to those page names (see `wants`).
//

#if DEBUG
import AppKit
import SwiftUI

@MainActor
enum SnapshotDriver {
    /// Page names given with `-RelaySnapshotOnly a,b,c`; nil captures everything.
    private static let only: Set<String>? = UserDefaults.standard.string(forKey: "RelaySnapshotOnly").map {
        Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// Names: apps, favorites, runs, backups, scripts, data, logs, rail, keys (keys-j + keys-x),
    /// subscription, app, backupdetail, quickpanel, rundetail, running (needs -RelaySampleRuns YES),
    /// assistant, settings, tasks, newtask, focus (each page again with its first field focused).
    static func wants(_ name: String) -> Bool { only?.contains(name) ?? true }

    /// A snapshot run quits by itself; nothing should stop it to ask.
    static var isRunning: Bool { UserDefaults.standard.string(forKey: "RelaySnapshotDir") != nil }

    static func startIfRequested() {
        guard let dir = UserDefaults.standard.string(forKey: "RelaySnapshotDir") else { return }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            await run(into: folder)
        }
    }

    private static func run(into folder: URL) async {
        let services = AppServices.shared
        let nav = services.nav
        // Wait for BoxJS (up to 20 s).
        for _ in 0..<40 where !services.boxModel.isDataLoaded {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(2))

        let dark = UserDefaults.standard.string(forKey: "RelaySnapshotAppearance") == "dark"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let suffix = dark ? "-dark" : ""

        for (name, item) in [("apps", SidebarItem.allApps), ("favorites", .favorites), ("runs", .runs), ("tasks", .tasks), ("backups", .backups),
                             ("scripts", .scripts), ("data", .data), ("logs", .logs)] where wants(name) {
            nav.go(item)
            try? await Task.sleep(for: .seconds(2))
            snapshotMain(to: folder.appendingPathComponent("\(name)\(suffix).png"))
            // `focus`: the page again with the cursor in its first field (no glow around it).
            if wants("focus"), let window = mainWindow, focusFirstField(in: window) {
                try? await Task.sleep(for: .seconds(1))
                snapshotMain(to: folder.appendingPathComponent("\(name)-focus\(suffix).png"))
                window.makeFirstResponder(nil)
            }
        }

        // The collapsed sidebar (icon rail), on the apps page with an app open; restored after.
        if wants("rail") {
            let expanded = nav.sidebarExpanded
            nav.sidebarExpanded = false
            nav.go(.allApps)
            nav.selectedApp = services.catalog.groups.first?.apps.first?.id
            try? await Task.sleep(for: .seconds(2))
            snapshotMain(to: folder.appendingPathComponent("rail\(suffix).png"))
            // The menus follow the navigator (Observation): 显示 now offers 展开边栏.
            // As when the menu opens: SwiftUI refreshes a menu's items then.
            for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
            }
            let titles = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] }.map(\.title) ?? []
            try? "显示 menu: \(titles.contains("展开边栏") ? "展开边栏" : titles.contains("收起边栏") ? "收起边栏 (stale)" : "none")"
                .write(to: folder.appendingPathComponent("rail-menu\(suffix).txt"), atomically: true, encoding: .utf8)
            // Hover tips (the driver can't hover, so it shows them by title).
            SidebarTips.shared.show(titled: "运行记录")
            try? await Task.sleep(for: .milliseconds(500))
            snapshotMain(to: folder.appendingPathComponent("rail-tip\(suffix).png"))
            if let name = services.catalog.groups.first(where: { $0.url != nil })?.name {
                SidebarTips.shared.show(titled: name)
                try? await Task.sleep(for: .milliseconds(500))
                snapshotMain(to: folder.appendingPathComponent("rail-tip-sub\(suffix).png"))
            }
            SidebarTips.shared.hideForSnapshot()
            nav.selectedApp = nil
            nav.sidebarExpanded = expanded
        }

        // Keyboard: J J selects the second app (its panel opens), X checks it (the batch bar),
        // esc clears the check, esc again closes the panel.
        nav.go(.allApps)
        try? await Task.sleep(for: .seconds(2))
        if wants("keys"), let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
            for key in ["j", "j"] {
                send(key, keyCode: 38, to: window)
                try? await Task.sleep(for: .milliseconds(400))
            }
            try? await Task.sleep(for: .seconds(1))
            snapshotMain(to: folder.appendingPathComponent("keys-j\(suffix).png"))
            let selected = nav.selectedApp ?? "none"
            send("x", keyCode: 7, to: window)
            try? await Task.sleep(for: .seconds(1))
            snapshotMain(to: folder.appendingPathComponent("keys-x\(suffix).png"))
            send("\u{1b}", keyCode: 53, to: window)
            try? await Task.sleep(for: .milliseconds(600))
            let afterFirstEsc = nav.selectedApp ?? "none"
            send("\u{1b}", keyCode: 53, to: window)
            try? await Task.sleep(for: .milliseconds(600))
            try? "selected after j j: \(selected); after esc: \(afterFirstEsc); after esc esc: \(nav.selectedApp ?? "none")".write(
                to: folder.appendingPathComponent("keys\(suffix).txt"), atomically: true, encoding: .utf8)
        }

        if wants("subscription"), let group = services.catalog.groups.first(where: { $0.url != nil && !$0.apps.isEmpty }), let url = group.url {
            nav.go(.subscription(url))
            try? await Task.sleep(for: .seconds(2))
            snapshotMain(to: folder.appendingPathComponent("subscription\(suffix).png"))
        }

        let app = services.catalog.groups.flatMap(\.apps).first { !($0.settings ?? []).isEmpty }
        if wants("app"), let app {
            nav.go(.allApps)
            nav.open(.app(id: app.id))
            try? await Task.sleep(for: .seconds(3))
            snapshotMain(to: folder.appendingPathComponent("app\(suffix).png"))
        }

        if wants("quickpanel") {
            QuickPanelController.shared.show(mode: .inApp)
            try? await Task.sleep(for: .seconds(2))
            if let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) {
                snapshot(panel, to: folder.appendingPathComponent("quickpanel\(suffix).png"))
            }
            QuickPanelController.shared.hide()
        }

        // Opening a backup only reads its content; nothing is written to BoxJS.
        if wants("backupdetail"), let backup = services.boxModel.boxData.globalbaks?.first {
            nav.go(.backups)
            try? await Task.sleep(for: .seconds(1))
            nav.open(.backup(id: backup.id))
            try? await Task.sleep(for: .seconds(3))
            snapshotMain(to: folder.appendingPathComponent("backupdetail\(suffix).png"))
        }

        // Pages that need their own setup keep their step next to the page (Stores/Snapshot/).
        if wants("rundetail") { await snapshotRunDetail(into: folder, suffix: suffix) }
        if wants("running") { await snapshotRunning(into: folder, suffix: suffix) }
        if wants("assistant") { await snapshotAssistant(into: folder, suffix: suffix) }
        if wants("newtask") { await snapshotNewTask(into: folder, suffix: suffix) }
        if wants("settings") { await snapshotSettings(into: folder, suffix: suffix) }

        let hotkeys = HotKeyCenter.shared
        let report = HotKeyCenter.Action.allCases.map { action in
            "\(action.rawValue): \(hotkeys.combos[action]?.display ?? "none") \(hotkeys.problems[action] ?? "ok")"
        }.joined(separator: "\n")
        try? report.write(to: folder.appendingPathComponent("done\(suffix).txt"), atomically: true, encoding: .utf8)
    }

    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(AppServices.mainWindowID) == true }
    }

    private static func send(_ characters: String, keyCode: UInt16, to window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) {
                // Key equivalents (esc → cancel button) go through performKeyEquivalent, as NSApp does.
                if type == .keyDown, window.performKeyEquivalent(with: event) { continue }
                window.sendEvent(event)
            }
        }
    }

    /// Puts the cursor in the window's first visible editable field (top-left first).
    @discardableResult
    static func focusFirstField(in window: NSWindow) -> Bool {
        var fields: [NSTextField] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor, !field.visibleRect.isEmpty {
                fields.append(field)
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        let first = fields.min { a, b in
            let ra = a.convert(a.bounds, to: nil), rb = b.convert(b.bounds, to: nil)
            return ra.maxY != rb.maxY ? ra.maxY > rb.maxY : ra.minX < rb.minX
        }
        guard let first else { return false }
        return window.makeFirstResponder(first)
    }

    static func snapshotMain(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(AppServices.mainWindowID) == true })
            ?? NSApp.mainWindow else { return }
        snapshot(window, to: url)
    }

    /// Row text of every outline/table view, since glass layers don't snapshot.
    private static func dumpRows(_ window: NSWindow, to url: URL) {
        var lines: [String] = []
        func visit(_ view: NSView) {
            if let table = view as? NSTableView {
                lines.append("== \(type(of: table)) rows=\(table.numberOfRows)")
                for row in 0..<min(table.numberOfRows, 40) {
                    guard let rowView = table.rowView(atRow: row, makeIfNecessary: true) else { continue }
                    lines.append("  " + texts(in: rowView).joined(separator: " | "))
                }
            }
            view.subviews.forEach(visit)
        }
        func texts(in view: NSView) -> [String] {
            var out: [String] = []
            if let label = view.accessibilityLabel(), !label.isEmpty { out.append(label) }
            if let value = view.accessibilityValue() as? String, !value.isEmpty { out.append(value) }
            for child in view.accessibilityChildren() ?? [] {
                if let element = child as? NSAccessibilityElement, let label = element.accessibilityLabel() { out.append(label) }
            }
            view.subviews.forEach { out += texts(in: $0) }
            return out
        }
        if let root = window.contentView?.superview ?? window.contentView { visit(root) }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func snapshot(_ window: NSWindow, to url: URL) {
        dumpRows(window, to: url.deletingPathExtension().appendingPathExtension("txt"))
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
