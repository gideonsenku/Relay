//
//  AssistantSnapshot.swift
//  RelayMac
//
//  DEBUG only: the `assistant` step of `SnapshotDriver`. Writes the AI 助手
//  page (`assistant<suffix>.png`; with `-RelayAssistantDir`, also its newest
//  saved conversation as `assistant-history`), a run's detail with the ⌘J panel
//  (`rundetail-ai`), the quick panel's "问 AI" row and its asking mode
//  (`quickpanel-ai`, `quickpanel-ask`) and Settings › AI 助手 (`settings-ai`).
//
//  `-RelaySnapshotAsk "<question>"` also types the question into the page's
//  composer and presses ↩, snapshots the answer (`assistant-ask`), and when a
//  write waits for approval presses ↩ on its card (`assistant-approved`); the
//  run panel is asked "为什么失败了？" the same way (`rundetail-ai-ask`). That
//  only happens against a BoxJS on 127.0.0.1 — Tools/E2E's server, whose
//  llm-mock plays the model (with `-RelayAssistantKey e2e-key` and a
//  `-RelayAssistantDir` scratch folder) — never the user's own.
//

#if DEBUG
import AppKit

extension SnapshotDriver {
    static func snapshotAssistant(into folder: URL, suffix: String) async {
        let services = AppServices.shared
        let nav = services.nav
        var report: [String] = []
        NSApp.activate()
        mainWindow?.makeKeyAndOrderFront(nil)

        nav.go(.assistant)
        try? await Task.sleep(for: .seconds(2))
        snapshotMain(to: folder.appendingPathComponent("assistant\(suffix).png"))

        // With a scratch `-RelayAssistantDir`, the newest saved conversation too (`assistant-history`).
        if UserDefaults.standard.string(forKey: "RelayAssistantDir") != nil, let latest = services.assistant.history.first {
            services.assistant.open(latest.id)
            try? await Task.sleep(for: .seconds(2))
            snapshotMain(to: folder.appendingPathComponent("assistant-history\(suffix).png"))
        }

        let question = UserDefaults.standard.string(forKey: "RelaySnapshotAsk")
        let local = URL(string: ApiManager.shared.baseURL)?.host == "127.0.0.1"
        if question != nil, !local {
            report.append("ask skipped: BoxJS is not 127.0.0.1")
        }
        if let question, local {
            report += await ask(question, folder: folder, name: "assistant", suffix: suffix)
        }

        if let record = RunHistory.shared.records.first(where: \.failed) ?? RunHistory.shared.records.first {
            services.assistantPage.runPanelShown = true
            nav.go(.runs)
            try? await Task.sleep(for: .milliseconds(500))
            nav.open(.run(id: record.id))
            try? await Task.sleep(for: .seconds(3))
            snapshotMain(to: folder.appendingPathComponent("rundetail-ai\(suffix).png"))
            if question != nil, local {
                report += await ask("为什么失败了？", folder: folder, name: "rundetail-ai", suffix: suffix)
            }
            services.assistantPage.runPanelShown = false
            nav.go(.runs)
        } else {
            report.append("rundetail-ai: no run records (launch with -RelaySampleRuns YES)")
        }

        QuickPanelController.shared.debugShow(query: "为什么签到失败")
        try? await Task.sleep(for: .seconds(1.5))
        if let panel = visiblePanel { snapshot(panel, to: folder.appendingPathComponent("quickpanel-ai\(suffix).png")) }
        QuickPanelController.shared.hide()
        QuickPanelController.shared.debugShow(query: "", asking: true)
        try? await Task.sleep(for: .seconds(1.5))
        if let panel = visiblePanel { snapshot(panel, to: folder.appendingPathComponent("quickpanel-ask\(suffix).png")) }
        QuickPanelController.shared.hide()

        await snapshotAssistantSettings(to: folder.appendingPathComponent("settings-ai\(suffix).png"))
        try? report.joined(separator: "\n").write(to: folder.appendingPathComponent("assistant\(suffix).txt"),
                                                    atomically: true, encoding: .utf8)
    }

    /// Types `question` into the window's composer, presses ↩, waits for the answer
    /// (and approves a pending write with ↩ on its card), snapshotting each stage.
    private static func ask(_ question: String, folder: URL, name: String, suffix: String) async -> [String] {
        let assistant = AppServices.shared.assistant
        guard let window = mainWindow, let composer = composerView(in: window.contentView?.superview) else {
            return ["\(name): no composer found"]
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(composer)
        composer.insertText(question, replacementRange: composer.selectedRange())
        try? await Task.sleep(for: .milliseconds(300))
        press("\r", keyCode: 36, in: window)
        var lines = ["\(name): sent \(question) running=\(assistant.isRunning)"]

        let approval = await waitUntil { assistant.phase == .awaitingApproval || !assistant.isRunning }
        try? await Task.sleep(for: .milliseconds(600))  // focus moves to the card, the stream settles
        snapshotMain(to: folder.appendingPathComponent("\(name)-ask\(suffix).png"))
        lines.append("\(name): phase \(assistant.phase) settled=\(approval)")
        if assistant.phase == .awaitingApproval {
            let responder = window.firstResponder.map { String(describing: type(of: $0)).prefix(40) } ?? "nil"
            lines.append("\(name): awaiting approval, first responder \(responder), composer focused \(window.firstResponder === composer)")
            press("\r", keyCode: 36, in: window)
            _ = await waitUntil { !assistant.isRunning }
            try? await Task.sleep(for: .milliseconds(500))
            snapshotMain(to: folder.appendingPathComponent("\(name)-approved\(suffix).png"))
            let calls = assistant.conversation.messages.flatMap(\.toolCalls).map { "\($0.name)=\($0.status.rawValue)" }
            lines.append("\(name): after ↩ \(calls.joined(separator: ", "))")
        }
        let last = assistant.conversation.messages.last
        lines.append("\(name): last \(last?.role.rawValue ?? "-") \(last?.error ?? last?.text.prefix(80).description ?? "")")
        return lines
    }

    private static func waitUntil(seconds: Double = 30, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 4) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return condition()
    }

    private static func composerView(in view: NSView?) -> ComposerNSTextView? {
        guard let view, !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let composer = view as? ComposerNSTextView { return composer }
        for sub in view.subviews {
            if let found = composerView(in: sub) { return found }
        }
        return nil
    }

    private static func press(_ characters: String, keyCode: UInt16, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) {
                window.sendEvent(event)
            }
        }
    }

    private static var visiblePanel: NSWindow? {
        NSApp.windows.first { $0 is NSPanel && $0.isVisible }
    }

    /// Settings opened on the AI 助手 pane through 设置… (the user's last pane is put back).
    private static func snapshotAssistantSettings(to url: URL) async {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: SettingsPane.storageKey)
        defaults.set(SettingsPane.assistant.rawValue, forKey: SettingsPane.storageKey)
        defer {
            if let previous { defaults.set(previous, forKey: SettingsPane.storageKey) } else { defaults.removeObject(forKey: SettingsPane.storageKey) }
        }
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
        else { return }
        NSApp.activate()
        menu.performActionForItem(at: index)
        var window: NSWindow?
        for _ in 0..<20 where window == nil {
            try? await Task.sleep(for: .milliseconds(250))
            window = NSApp.windows.first { $0.isVisible && ($0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true || $0.title == "AI 助手") }
        }
        guard let window else { return }
        try? await Task.sleep(for: .seconds(2))
        snapshot(window, to: url)
        window.close()
    }
}
#endif
