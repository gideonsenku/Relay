//
//  AccentTableSelection.swift
//  RelayMac
//
//  A SwiftUI `Table` draws its selected rows with the system accent and
//  ignores `.tint`, and AppKit offers no public way to change that colour at
//  runtime. `.accentTableSelection()` marks the table under it, and the row
//  views' `drawSelection(in:)` is replaced (Objective-C runtime, only for
//  marked tables; every other table keeps the original) to draw the same
//  rounded inset highlight in the BoxJS theme colour (`AccentPalette.fill`)
//  while the table is focused and the system's grey otherwise. Adjacent
//  selected rows still merge. Text on the fill reads
//  `backgroundProminence == .increased` and uses `palette.onFill`, so light
//  theme colours get dark text.
//

import AppKit
import ObjectiveC
import SwiftUI

extension View {
    /// Apply to a `Table`: its selected rows use the BoxJS accent instead of the system one.
    func accentTableSelection() -> some View {
        modifier(AccentTableSelectionModifier())
    }
}

extension View {
    /// Apply to a cell of an `.accentTableSelection()` table: on the selected row of the
    /// focused table, `.primary` / `.secondary` / `.tertiary` text inside follow the
    /// palette's on-fill colours (dark text on light theme colours), not the system white.
    func onAccentSelection() -> some View {
        modifier(OnAccentSelectionStyle())
    }
}

private struct OnAccentSelectionStyle: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentPalette) private var palette

    func body(content: Content) -> some View {
        if prominence == .increased {
            content.foregroundStyle(palette.onFill, palette.onFillSecondary, palette.onFillSecondary)
        } else {
            content
        }
    }
}

private struct AccentTableSelectionModifier: ViewModifier {
    @Environment(\.accentPalette) private var palette

    func body(content: Content) -> some View {
        content.background(TableSelectionPainter(fill: NSColor(palette.fill)))
    }
}

/// An empty view laid out behind the table; it finds the table it sits under
/// and marks it, and the row-view hook below does the drawing.
private struct TableSelectionPainter: NSViewRepresentable {
    let fill: NSColor

    func makeNSView(context: Context) -> TableLocatorView { TableLocatorView() }

    func updateNSView(_ view: TableLocatorView, context: Context) {
        view.fill = fill
        // Not during SwiftUI's update pass, which may run inside the table's delegate calls.
        DispatchQueue.main.async { view.attach() }
    }
}

private final class TableLocatorView: NSView {
    var fill: NSColor = .controlAccentColor
    private weak var table: NSTableView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        table = nil
        hookedRows = false
        // The table is created in the same update; look once it is in the window,
        // and again once a page it replaces has left.
        DispatchQueue.main.async { [weak self] in self?.attach() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.attach() }
    }

    func attach() {
        guard window != nil else { return }
        if let current = table, current.window == nil || overlap(with: current) == 0 {
            table = nil
            hookedRows = false
        }
        if table == nil { table = locateTable() }
        guard let table else {
            retryLater()
            return
        }
        let changed = table.relayAccentSelectionFill != fill
        guard changed || !hookedRows else { return }
        table.relayAccentSelectionFill = fill
        var sawRow = false
        var hookedNew = false
        table.enumerateAvailableRowViews { row, _ in
            sawRow = true
            hookedNew = RowSelectionHook.install(on: type(of: row)) || hookedNew
        }
        if changed || hookedNew {
            table.enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
        }
        hookedRows = sawRow
        // Rows appear after the first data load.
        if !sawRow { retryLater() }
    }

    private var hookedRows = false

    private var retries = 0

    private func retryLater() {
        guard retries < 20 else { return }
        retries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.attach() }
    }

    /// The table whose scroll view overlaps this view the most (this view is the
    /// table's background, so it covers the same frame), searching the nearest
    /// ancestor that holds one. A page being replaced can still be on screen
    /// with a table in the same place; one no locator has claimed yet wins.
    private func locateTable() -> NSTableView? {
        var ancestor = superview
        while let current = ancestor {
            var best: (table: NSTableView, area: CGFloat, unclaimed: Bool)?
            func visit(_ view: NSView) {
                if let table = view as? NSTableView {
                    let area = overlap(with: table)
                    let unclaimed = table.relayAccentSelectionFill == nil
                    if area > 0, best.map({ area > $0.area || (area == $0.area && unclaimed && !$0.unclaimed) }) ?? true {
                        best = (table, area, unclaimed)
                    }
                }
                view.subviews.forEach(visit)
            }
            visit(current)
            if let best { return best.table }
            ancestor = current.superview
        }
        return nil
    }

    private func overlap(with table: NSTableView) -> CGFloat {
        guard let scroll = table.enclosingScrollView, table.window === window else { return 0 }
        let shared = scroll.convert(scroll.bounds, to: nil).intersection(convert(bounds, to: nil))
        return shared.isNull ? 0 : shared.width * shared.height
    }
}

// MARK: - Row view hook

nonisolated(unsafe) private var accentFillKey: UInt8 = 0

private extension NSTableView {
    var relayAccentSelectionFill: NSColor? {
        get { objc_getAssociatedObject(self, &accentFillKey) as? NSColor }
        set { objc_setAssociatedObject(self, &accentFillKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

/// Replaces `drawSelection(in:)` on the row view classes SwiftUI uses. Rows of
/// tables that did not opt in (no fill set) keep the original drawing.
@MainActor
private enum RowSelectionHook {
    private static var hooked = Set<ObjectIdentifier>()

    /// `true` when the class was hooked by this call.
    static func install(on cls: AnyClass) -> Bool {
        guard hooked.insert(ObjectIdentifier(cls)).inserted else { return false }
        let selector = #selector(NSTableRowView.drawSelection(in:))
        guard let method = class_getInstanceMethod(cls, selector) else { return false }
        typealias Draw = @convention(c) (NSTableRowView, Selector, NSRect) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Draw.self)
        let replacement: @convention(block) (NSTableRowView, NSRect) -> Void = { row, dirtyRect in
            if let fill = (row.superview as? NSTableView)?.relayAccentSelectionFill {
                MainActor.assumeIsolated { drawSelection(of: row, fill: fill) }
            } else {
                original(row, selector, dirtyRect)
            }
        }
        let imp = imp_implementationWithBlock(replacement)
        // Inherited: add an override on this class only, so its superclass keeps its drawing.
        if !class_addMethod(cls, selector, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
        return true
    }

    /// Same geometry for both states, so focusing the table only changes the colour.
    private static func drawSelection(of row: NSTableRowView, fill: NSColor) {
        let color = row.isEmphasized ? fill : NSColor.unemphasizedSelectedContentBackgroundColor
        let rect = row.bounds.insetBy(dx: 10, dy: 0)
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = min(8, rect.height / 2)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        // A selected neighbour shares the edge: square those corners off.
        let topY = row.isFlipped ? rect.minY : rect.maxY - radius
        let bottomY = row.isFlipped ? rect.maxY - radius : rect.minY
        if row.isPreviousRowSelected {
            NSRect(x: rect.minX, y: topY, width: rect.width, height: radius).fill()
        }
        if row.isNextRowSelected {
            NSRect(x: rect.minX, y: bottomY, width: rect.width, height: radius).fill()
        }
    }
}
