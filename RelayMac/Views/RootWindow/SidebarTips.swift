//
//  SidebarTips.swift
//  RelayMac
//
//  Hover tips for the sidebar (方向 D): a small dark label beside the item with
//  its name, what the row doesn't show (count, status, what a tool is for) and
//  its shortcut. The window draws it over the panel, so the sidebar's clipping
//  and the subscriptions' scroll view don't cut it. The first tip waits a
//  moment; moving on to the next item swaps it at once, like menu bar tips.
//  A click hides it until the pointer leaves the item.
//

import Observation
import SwiftUI

struct SidebarTip: Equatable {
    var title: String
    var detail: String?
    var shortcut: String?

    init(_ title: String, detail: String? = nil, shortcut: String? = nil) {
        self.title = title
        self.detail = detail
        self.shortcut = shortcut
    }

    /// For VoiceOver, which can't see the label.
    var spoken: String {
        [title, detail].compactMap { $0 }.joined(separator: "，")
    }
}

@MainActor @Observable
final class SidebarTips {
    static let shared = SidebarTips()
    /// The window's coordinate space; anchors are measured in it.
    nonisolated static let space = "relay.window"

    struct Shown: Equatable {
        let id: UUID
        var tip: SidebarTip
        var anchor: CGRect
    }

    private(set) var current: Shown?

    @ObservationIgnored private var hovered: UUID?
    @ObservationIgnored private var suppressed: UUID?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var lastHidden = Date.distantPast
    #if DEBUG
    @ObservationIgnored private var registered: [UUID: (SidebarTip, CGRect)] = [:]
    #endif

    func enter(_ id: UUID, _ tip: SidebarTip, anchor: CGRect, delay: Duration) {
        hovered = id
        guard id != suppressed else { return }
        hiding?.cancel()
        pending?.cancel()
        let next = Shown(id: id, tip: tip, anchor: anchor)
        // Warm: a tip is up or just went away, so the next one follows the pointer at once.
        if current != nil || Date().timeIntervalSince(lastHidden) < 0.35 {
            current = next
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.hovered == id else { return }
            withAnimation(.easeOut(duration: 0.1)) { self.current = next }
        }
    }

    func exit(_ id: UUID) {
        if suppressed == id { suppressed = nil }
        guard hovered == id else { return }
        hovered = nil
        pending?.cancel()
        guard current?.id == id else { return }
        // A short grace, so the label doesn't blink between neighbouring items.
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled, self.hovered == nil else { return }
            self.hide()
        }
    }

    /// The item was clicked: hide the tip until the pointer leaves it.
    func clicked() {
        suppressed = hovered
        pending?.cancel()
        hide()
    }

    /// The item moved (the subscriptions scrolled) or its text changed while shown.
    func update(_ id: UUID, tip: SidebarTip? = nil, anchor: CGRect? = nil) {
        #if DEBUG
        if let old = registered[id] { registered[id] = (tip ?? old.0, anchor ?? old.1) }
        #endif
        guard var shown = current, shown.id == id else { return }
        if let tip { shown.tip = tip }
        if let anchor { shown.anchor = anchor }
        if shown != current { current = shown }
    }

    func removed(_ id: UUID) {
        #if DEBUG
        registered[id] = nil
        #endif
        if hovered == id { hovered = nil }
        if suppressed == id { suppressed = nil }
        if current?.id == id { hide() }
    }

    private func hide() {
        hiding?.cancel()
        guard current != nil else { return }
        lastHidden = Date()
        withAnimation(.easeOut(duration: 0.1)) { current = nil }
    }

    #if DEBUG
    func register(_ id: UUID, _ tip: SidebarTip, anchor: CGRect) {
        registered[id] = (tip, anchor)
    }

    /// The snapshot driver can't hover: show the tip of the item with this title.
    func show(titled title: String) {
        guard let match = registered.first(where: { $0.value.0.title == title }) else { return }
        current = Shown(id: match.key, tip: match.value.0, anchor: match.value.1)
    }

    func hideForSnapshot() { current = nil }
    #endif
}

extension View {
    /// Shows `tip` beside this sidebar item while the pointer rests on it.
    func sidebarTip(_ tip: SidebarTip, delay: Duration = .milliseconds(450)) -> some View {
        modifier(SidebarTipModifier(tip: tip, delay: delay))
    }
}

/// The item's frame, kept without redrawing the item when it moves.
private final class TipAnchor {
    var rect = CGRect.zero
}

private struct SidebarTipModifier: ViewModifier {
    let tip: SidebarTip
    let delay: Duration

    @State private var id = UUID()
    @State private var anchor = TipAnchor()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarTips.space)) } action: { rect in
                anchor.rect = rect
                #if DEBUG
                SidebarTips.shared.register(id, tip, anchor: rect)
                #endif
                SidebarTips.shared.update(id, anchor: rect)
            }
            .onHover { inside in
                if inside {
                    SidebarTips.shared.enter(id, tip, anchor: anchor.rect, delay: delay)
                } else {
                    SidebarTips.shared.exit(id)
                }
            }
            .onChange(of: tip) { _, new in SidebarTips.shared.update(id, tip: new) }
            .onDisappear { SidebarTips.shared.removed(id) }
            .accessibilityHint(tip.detail ?? "")
    }
}

/// Drawn by `MainWindowView` over the whole window; never takes clicks.
/// Tips line up just past the sidebar's edge, beside the item they name.
struct SidebarTipLayer: View {
    @Environment(MacNavigator.self) private var nav
    private let tips = SidebarTips.shared

    var body: some View {
        let edge = nav.sidebarExpanded ? SidebarView.width : SidebarView.railWidth
        ZStack(alignment: .topLeading) {
            Color.clear
            if let shown = tips.current {
                SidebarTipLabel(tip: shown.tip)
                    .alignmentGuide(.leading) { _ in -max(edge + 6, shown.anchor.maxX + 8) }
                    .alignmentGuide(.top) { d in -(shown.anchor.midY - d.height / 2).rounded() }
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SidebarTipLabel: View {
    let tip: SidebarTip

    private static let fill = RColor.dynamic(0x1E1E22, 0x34343A)
    private static let border = RColor.dynamic(0x000000, 0xFFFFFF, lightAlpha: 0, darkAlpha: 0.1)

    var body: some View {
        HStack(spacing: 7) {
            Text(tip.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
            if let detail = tip.detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.62))
            }
            if let shortcut = tip.shortcut {
                Text(shortcut)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.horizontal, 4)
                    .frame(minWidth: 18, minHeight: 17)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .lineLimit(1)
        .padding(.leading, 9)
        .padding(.trailing, tip.shortcut == nil ? 9 : 5)
        .frame(height: 26)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Self.fill)
                .shadow(color: RColor.shadow, radius: 8, y: 3)
        }
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Self.border, lineWidth: 1))
        .fixedSize()
    }
}
