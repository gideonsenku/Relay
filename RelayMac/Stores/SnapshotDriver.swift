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

    /// Names: apps, favorites, runs, backups, scripts, data, logs, keys (keys-j + quicklook),
    /// subscription, app, backupdetail, quickpanel, rundetail, running (needs -RelaySampleRuns YES),
    /// assistant, settings.
    static func wants(_ name: String) -> Bool { only?.contains(name) ?? true }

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

        for (name, item) in [("apps", SidebarItem.allApps), ("favorites", .favorites), ("runs", .runs), ("backups", .backups),
                             ("scripts", .scripts), ("data", .data), ("logs", .logs)] where wants(name) {
            nav.go(item)
            try? await Task.sleep(for: .seconds(2))
            snapshotMain(to: folder.appendingPathComponent("\(name)\(suffix).png"))
        }

        // Keyboard: J J moves the selection, space opens quick look, esc closes it.
        nav.go(.allApps)
        try? await Task.sleep(for: .seconds(2))
        if wants("keys"), let window = mainWindow, let table = firstTable(in: window.contentView?.superview) {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(table)
            for key in ["j", "j"] {
                send(key, keyCode: 38, to: window)
                try? await Task.sleep(for: .milliseconds(400))
            }
            snapshotMain(to: folder.appendingPathComponent("keys-j\(suffix).png"))
            send(" ", keyCode: 49, to: window)
            try? await Task.sleep(for: .seconds(2))
            // Quick look is a popover (older builds used a sheet).
            if let shown = window.attachedSheet ?? popoverWindow {
                snapshot(shown, to: folder.appendingPathComponent("quicklook\(suffix).png"))
                // A sheet is key and gets esc itself; a popover leaves focus in the table.
                send("\u{1b}", keyCode: 53, to: shown === window.attachedSheet ? shown : window)
                try? await Task.sleep(for: .seconds(1))
            }
            let afterEsc = window.attachedSheet != nil || popoverWindow != nil
            send(" ", keyCode: 49, to: window)
            try? await Task.sleep(for: .seconds(2))
            var afterSpace = "no quick look"
            if let shown = window.attachedSheet ?? popoverWindow {
                send(" ", keyCode: 49, to: shown === window.attachedSheet ? shown : window)
                try? await Task.sleep(for: .seconds(1))
                afterSpace = (window.attachedSheet == nil && popoverWindow == nil) ? "closed by space" : "still open"
            }
            try? "quick look open after esc: \(afterEsc); reopened then space: \(afterSpace)".write(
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
        if wants("settings") { await snapshotSettings(into: folder, suffix: suffix) }

        let hotkeys = HotKeyCenter.shared
        let report = HotKeyCenter.Action.allCases.map { action in
            "\(action.rawValue): \(hotkeys.combos[action]?.display ?? "none") \(hotkeys.problems[action] ?? "ok")"
        }.joined(separator: "\n")
        try? report.write(to: folder.appendingPathComponent("done\(suffix).txt"), atomically: true, encoding: .utf8)
    }

    /// A visible popover's window (NSPopover hosts its content in a private window class).
    private static var popoverWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
    }

    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(AppServices.mainWindowID) == true }
    }

    private static func firstTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView, !(table is NSOutlineView) || String(describing: type(of: table)).contains("Table") {
            if String(describing: type(of: table)).contains("TableView") { return table }
        }
        for sub in view.subviews {
            if let found = firstTable(in: sub) { return found }
        }
        return nil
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
