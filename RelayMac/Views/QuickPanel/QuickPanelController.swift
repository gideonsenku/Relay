//
//  QuickPanelController.swift
//  RelayMac
//
//  The ⌥Space panel (and ⌘K inside Relay): a floating, non-activating panel,
//  so it opens over whatever app is in front without pulling Relay forward.
//  Type to find an app; ↩ opens it in Relay, ⌘↩ runs it right there, ⌘1–9
//  run the listed apps directly.
//

import AppKit
import SwiftUI

private final class FloatingPanel: NSPanel {
    /// Gets every key down first; returns whether it was used.
    var keyHandler: (@MainActor (NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Key equivalents reach the window before the main menu, so ⌘1–9 and the
    /// actions' shortcuts mean the panel's rows here, not 前往 › 收藏 etc.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !isComposing, keyHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !isComposing, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        QuickPanelController.shared.hide()
    }

    /// An input method is composing (pinyin with candidates showing): ↩, esc
    /// and the arrows belong to it.
    private var isComposing: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() == true
    }
}

@MainActor
final class QuickPanelController: NSObject, NSWindowDelegate {
    static let shared = QuickPanelController()

    enum Mode { case global, inApp }

    private var panel: FloatingPanel?
    private let model = QuickPanelModel()

    var isVisible: Bool { panel?.isVisible == true }

    /// `asking`: the 询问 AI 助手 hotkey, where whatever is typed goes to the assistant.
    func toggle(asking: Bool = false) {
        if isVisible, model.isAsking == asking {
            hide()
        } else {
            show(mode: .global, asking: asking)
        }
    }

    func show(mode: Mode, asking: Bool = false) {
        let panel = panel ?? makePanel()
        self.panel = panel
        model.reset(asking: asking)
        panel.appearance = Self.preferredAppearance
        place(panel, height: model.preferredHeight)
        if mode == .inApp { NSApp.activate() }
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    #if DEBUG
    /// Snapshot runs: the panel with `query` already typed.
    func debugShow(query: String, asking: Bool = false) {
        show(mode: .inApp, asking: asking)
        model.query = query
    }
    #endif

    /// Follows the rows as the query changes, keeping the top edge where it is.
    func fit(height: CGFloat) {
        guard let panel, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func makePanel() -> FloatingPanel {
        // Borderless, so the window is exactly the glass: a title bar (even a
        // hidden one) adds a strip AppKit keeps when it sizes the window to the content.
        let panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: QuickPanelMetrics.width, height: 400),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self
        panel.keyHandler = { [weak self] event in
            self?.model.handle(event) ?? false
        }

        let services = AppServices.shared
        let root = QuickPanelView(model: model)
            .themedAccent()
            .environmentObject(services.boxModel)
            .environmentObject(services.catalog)
            .environmentObject(ApiManager.shared)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }

    /// Centered on the screen with the pointer, its top a fifth of the way down,
    /// so it grows and shrinks downwards like Spotlight.
    private func place(_ panel: NSPanel, height: CGFloat) {
        let width = QuickPanelMetrics.width
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            panel.setFrame(NSRect(x: 0, y: 0, width: width, height: height), display: false)
            panel.center()
            return
        }
        let top = visible.maxY - (visible.height / 5).rounded()
        panel.setFrame(NSRect(x: (visible.midX - width / 2).rounded(), y: top - height, width: width, height: height),
                       display: false)
    }

    /// Relay's own 外观 setting, as the main window applies it.
    private static var preferredAppearance: NSAppearance? {
        let raw = UserDefaults.standard.string(forKey: ThemePreference.storageKey) ?? ThemePreference.auto.rawValue
        switch ThemePreference(rawValue: raw) {
        case .light?: return NSAppearance(named: .aqua)
        case .dark?: return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }
}
