//
//  MacJavaScriptCodeEditor.swift
//  RelayMac
//

import AppKit
import Highlighter
import SwiftUI

struct MacJavaScriptCodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let textView = AppearanceAwareTextView(frame: .zero, textContainer: textContainer)
        textView.focusRingType = .none
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.usesAdaptiveColorMappingForDarkAppearance = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = NSColor.labelColor
        textView.backgroundColor = NSColor.textBackgroundColor
        textView.insertionPointColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.string = text
        textView.delegate = context.coordinator
        textView.onAppearanceChange = { [weak coordinator = context.coordinator] appearance in
            coordinator?.applyTheme(for: appearance)
        }

        let scrollView = AppearanceAwareScrollView()
        scrollView.focusRingType = .none
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.textBackgroundColor
        scrollView.documentView = textView
        scrollView.onAppearanceChange = { [weak coordinator = context.coordinator] appearance in
            coordinator?.applyTheme(for: appearance)
        }

        context.coordinator.textView = textView
        context.coordinator.applyTheme(for: scrollView.effectiveAppearance)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.applyTheme(for: nsView.effectiveAppearance)
        guard let textView = context.coordinator.textView else { return }
        if textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(selectedRange)
            context.coordinator.rehighlightText()
        }
    }

    final class AppearanceAwareScrollView: NSScrollView {
        var onAppearanceChange: ((NSAppearance) -> Void)?

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            onAppearanceChange?(effectiveAppearance)
        }
    }

    final class AppearanceAwareTextView: NSTextView {
        var onAppearanceChange: ((NSAppearance) -> Void)?

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            onAppearanceChange?(effectiveAppearance)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        weak var textView: NSTextView?
        private let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        /// nil until the first appearance is known.
        private var themeName: String?
        private var pendingHighlight: DispatchWorkItem?
        /// Bumped by every request, so only the newest result is applied.
        private var generation = 0

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            text = textView?.string ?? ""
            // Colour once typing pauses; new characters take the typing attributes meanwhile.
            pendingHighlight?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.rehighlightText() }
            pendingHighlight = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }

        func applyTheme(for appearance: NSAppearance) {
            guard let textView else { return }
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let name = isDark ? "atom-one-dark" : "atom-one-light"
            // The themes' own backgrounds (highlight.js atom-one-dark / atom-one-light).
            let background = isDark ? NSColor(srgbRed: 0x28 / 255, green: 0x2C / 255, blue: 0x34 / 255, alpha: 1)
                : NSColor(srgbRed: 0xFA / 255, green: 0xFA / 255, blue: 0xFA / 255, alpha: 1)
            let foreground = isDark ? NSColor(calibratedRed: 0.79, green: 0.82, blue: 0.85, alpha: 1) : NSColor(calibratedWhite: 0.2, alpha: 1)
            textView.backgroundColor = background
            textView.insertionPointColor = foreground
            textView.typingAttributes = [
                .font: codeFont,
                .foregroundColor: foreground
            ]
            textView.enclosingScrollView?.backgroundColor = background
            // `textColor` recolours every character, so only when the theme changes, followed by
            // highlighting (SwiftUI calls this on every update).
            guard name != themeName else { return }
            themeName = name
            textView.textColor = foreground
            rehighlightText()
        }

        /// Colours the text with highlight.js on `EditorHighlighter`'s queue and applies
        /// the result if the text hasn't changed since; only attributes change, so the
        /// text, the selection and the undo stack stay as they are.
        func rehighlightText() {
            pendingHighlight?.cancel()
            pendingHighlight = nil
            guard let textView, let themeName else { return }
            generation += 1
            let ticket = generation
            let source = textView.string
            EditorHighlighter.shared.highlight(source, theme: themeName, fontName: codeFont.fontName, size: codeFont.pointSize) { [weak self] highlighted in
                guard let self, ticket == self.generation, let textView = self.textView,
                      let storage = textView.textStorage, let highlighted,
                      highlighted.string == source, storage.string == source else { return }
                storage.beginEditing()
                highlighted.enumerateAttributes(in: NSRange(location: 0, length: highlighted.length)) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
                storage.endEditing()
            }
        }
    }
}

/// highlight.js for the script editor, off the main thread. `JSContext` isn't
/// thread-safe, so the highlighter lives on one serial queue; making it loads the
/// library (a few tenths of a second), which used to stall the first visit to 脚本.
private final class EditorHighlighter: @unchecked Sendable {
    static let shared = EditorHighlighter()

    private let queue = DispatchQueue(label: "com.relay.editor-highlighter", qos: .userInitiated)
    private var highlighter: Highlighter?
    private var loaded = false
    private var theme: String?

    /// `completion` runs on the main thread, with nil when highlight.js couldn't colour it.
    func highlight(_ source: String, theme: String, fontName: String, size: CGFloat,
                   completion: @escaping (NSAttributedString?) -> Void) {
        queue.async {
            if !self.loaded {
                self.loaded = true
                self.highlighter = Highlighter()
                self.highlighter?.ignoreIllegals = true
            }
            if self.theme != theme, self.highlighter?.setTheme(theme, withFont: fontName, ofSize: size) == true {
                self.theme = theme
            }
            let result = source.utf16.count < 400_000
                ? self.highlighter?.highlight(source, as: "javascript", doFastRender: false)
                : nil
            DispatchQueue.main.async { completion(result) }
        }
    }
}
