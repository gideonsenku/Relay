//
//  RunLogView.swift
//  RelayMac
//
//  A run's output as the design's "运行日志": one line per console.log line,
//  error and warning lines tinted across the full width, read-only and
//  selectable, with the standard find bar. BoxJS returns the output as plain
//  text without timestamps, so lines carry no time column.
//

import AppKit
import SwiftUI

/// A run's output split into lines and classified by the conventions of
/// chavyleung's Env.js, which nearly every BoxJS script uses: `$.warn` /
/// `$.error` prefix `[WARN] ` / `[ERROR] `, and `$.logErr` writes
/// `❗️<name>, 错误!` followed by the error. An exception BoxJS reports
/// separately is appended as error lines.
struct RunOutput: Equatable {
    enum Kind { case info, warning, error }

    struct Line: Equatable {
        let text: String
        let kind: Kind
    }

    let lines: [Line]
    /// Shown instead of an empty log.
    let placeholder: String

    init(_ record: RunRecord) {
        placeholder = record.isRunning ? "等待脚本返回…" : "脚本没有输出"
        var lines: [Line] = []
        let output = (record.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var errorBlock = 0
        for raw in output.isEmpty ? [] : output.components(separatedBy: .newlines) {
            let text = raw.trimmingCharacters(in: .whitespaces)
            var kind = Kind.info
            if text.hasPrefix("[ERROR]") || text.hasPrefix("❗️") {
                kind = .error
                errorBlock = text.hasPrefix("❗️") ? 3 : 0
            } else if errorBlock > 0, !text.isEmpty, !text.hasPrefix("🔔") {
                // The lines `$.logErr` writes after its header.
                kind = .error
                errorBlock -= 1
            } else {
                errorBlock = 0
                if text.hasPrefix("[WARN]") || text.hasPrefix("⚠️") { kind = .warning }
            }
            lines.append(Line(text: raw, kind: kind))
        }
        if let exception = record.exception?.trimmingCharacters(in: .whitespacesAndNewlines), !exception.isEmpty,
           !output.contains(exception) {
            if !lines.isEmpty { lines.append(Line(text: "", kind: .info)) }
            lines += exception.components(separatedBy: .newlines).map { Line(text: $0, kind: .error) }
        }
        self.lines = lines
    }

    private init(lines: [Line], placeholder: String) {
        self.lines = lines
        self.placeholder = placeholder
    }

    /// Only the warning and error lines (the run page's 只看问题).
    var problemsOnly: RunOutput {
        RunOutput(lines: lines.filter { $0.kind != .info }, placeholder: "没有警告或错误")
    }

    var isEmpty: Bool { lines.isEmpty }
    var text: String { lines.map(\.text).joined(separator: "\n") }
    var lineCount: Int { lines.count }

    /// Consecutive lines of one kind count once ("1 个错误" for a three-line stack).
    func count(_ kind: Kind) -> Int {
        var count = 0
        var previous: Kind?
        for line in lines {
            if line.kind == kind, previous != kind { count += 1 }
            previous = line.kind
        }
        return count
    }

    /// The notification the script sent, from Env.js's "📣系统通知📣" block.
    var notification: String? {
        guard let start = lines.firstIndex(where: { $0.text.contains("📣系统通知📣") }) else { return nil }
        let body = lines[(start + 1)...]
            .prefix { !$0.text.hasPrefix("🔔") && !$0.text.contains("📣") }
            .map { $0.text.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // The first line is the script's name; the rest is what the user was told.
        let message = body.dropFirst().prefix(3).joined(separator: "\n")
        return message.isEmpty ? body.first : message
    }
}

/// Status colours shared by the run pages. Red, amber and green only ever mark
/// failures, warnings and successes, always next to an icon and words; the
/// text variants are darker (light) or lighter (dark) so they stay readable.
enum RunColors {
    static let errorText = Color(nsColor: .runErrorText)
    static let warningText = Color(nsColor: .runWarningText)
    static let errorFill = Color(nsColor: .runErrorFill)
    static let successFill = Color(nsColor: .runSuccessFill)
}

extension NSColor {
    fileprivate static func appearance(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let runErrorText = appearance(light: NSColor(srgbRed: 0.71, green: 0.14, blue: 0.09, alpha: 1),
                                         dark: NSColor(srgbRed: 0.99, green: 0.65, blue: 0.65, alpha: 1))
    static let runWarningText = appearance(light: NSColor(srgbRed: 0.58, green: 0.22, blue: 0.05, alpha: 1),
                                           dark: NSColor(srgbRed: 0.99, green: 0.83, blue: 0.30, alpha: 1))
    static let runErrorFill = appearance(light: NSColor.systemRed.withAlphaComponent(0.08),
                                         dark: NSColor.systemRed.withAlphaComponent(0.16))
    static let runWarningFill = appearance(light: NSColor.systemYellow.withAlphaComponent(0.16),
                                           dark: NSColor.systemOrange.withAlphaComponent(0.14))
    static let runSuccessFill = appearance(light: NSColor.systemGreen.withAlphaComponent(0.09),
                                           dark: NSColor.systemGreen.withAlphaComponent(0.14))
}

/// Lets the toolbar open the text view's find bar.
@MainActor
final class LogFinder {
    weak var textView: NSTextView?

    func showFindBar() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(item)
    }
}

/// Read-only, selectable, monospaced output with the standard find bar. It is as
/// tall as its text and scrolls once the page runs out of room.
struct LogTextView: NSViewRepresentable {
    let output: RunOutput
    var finder: LogFinder?

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let lineHeight: CGFloat = 22
    static let inset = NSSize(width: 9, height: 8)

    func makeNSView(context: Context) -> LogScrollView {
        let storage = NSTextStorage()
        let layout = LineFillLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let textView = NSTextView(frame: .zero, textContainer: container)
        textView.focusRingType = .none
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.textContainerInset = Self.inset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel("运行日志")

        let scroll = LogScrollView()
        scroll.focusRingType = .none
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.findBarPosition = .aboveContent
        scroll.documentView = textView
        storage.setAttributedString(Self.attributed(output))
        finder?.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: LogScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        finder?.textView = textView
        guard context.coordinator.output != output else { return }
        textView.textStorage?.setAttributedString(Self.attributed(output))
        context.coordinator.output = output
        scroll.invalidateIntrinsicContentSize()
    }

    func makeCoordinator() -> Coordinator { Coordinator(output: output) }

    final class Coordinator {
        var output: RunOutput
        /// Text height for a width, so layout passes don't re-measure long output.
        var measured: (output: RunOutput, width: CGFloat, height: CGFloat)?
        init(output: RunOutput) { self.output = output }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LogScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 480
        let textHeight: CGFloat
        if let measured = context.coordinator.measured, measured.width == width, measured.output == output {
            textHeight = measured.height
        } else {
            let textWidth = max(width - Self.inset.width * 2 - 10, 40)
            let bounds = Self.attributed(output).boundingRect(
                with: NSSize(width: textWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
            textHeight = ceil(bounds.height)
            context.coordinator.measured = (output, width, textHeight)
        }
        var height = textHeight + Self.inset.height * 2
        if nsView.isFindBarVisible, let bar = nsView.findBarView { height += bar.frame.height }
        if let available = proposal.height { height = min(height, available) }
        return CGSize(width: width, height: max(height, 44))
    }

    static func attributed(_ output: RunOutput) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byCharWrapping
        let baseline = (lineHeight - (font.ascender - font.descender)) / 2
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph, .baselineOffset: baseline, .foregroundColor: NSColor.labelColor
        ]
        guard !output.isEmpty else {
            var placeholder = base
            placeholder[.foregroundColor] = NSColor.secondaryLabelColor
            return NSAttributedString(string: output.placeholder, attributes: placeholder)
        }
        let result = NSMutableAttributedString()
        for (index, line) in output.lines.enumerated() {
            var attributes = base
            switch line.kind {
            case .info: break
            case .warning:
                attributes[.foregroundColor] = NSColor.runWarningText
                attributes[.runLineFill] = NSColor.runWarningFill
            case .error:
                attributes[.foregroundColor] = NSColor.runErrorText
                attributes[.runLineFill] = NSColor.runErrorFill
            }
            let text = index < output.lines.count - 1 ? line.text + "\n" : line.text
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        return result
    }
}

/// Grows with its text (see `LogTextView.sizeThatFits`) and asks for a new size
/// when the find bar opens or closes.
final class LogScrollView: NSScrollView {
    override var isFindBarVisible: Bool {
        didSet { invalidateIntrinsicContentSize() }
    }
}

extension NSAttributedString.Key {
    /// A colour filled behind the whole line, edge to edge.
    static let runLineFill = NSAttributedString.Key("RelayRunLineFill")
}

/// Fills `runLineFill` across the text view's full width, so a tinted line reads
/// as a row rather than a highlight that stops where the text does.
final class LineFillLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let textView = textContainers.first?.textView {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            storage.enumerateAttribute(.runLineFill, in: characters) { value, range, _ in
                guard let color = value as? NSColor else { return }
                color.setFill()
                let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    NSRect(x: 0, y: rect.minY + origin.y, width: textView.bounds.width, height: rect.height)
                        .fill(using: .sourceOver)
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
