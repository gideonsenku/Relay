//
//  AssistantComposer.swift
//  RelayMac
//
//  The message field (design board "运行详情" › AI 助手): files waiting to be
//  sent, a growing text view, 添加文件 (⇧⌘A in 文件), "↩ 发送 · ⇧↩ 换行" and
//  the send button, which becomes 停止 while the assistant works. ↩ sends and
//  ⇧↩ / ⌥↩ start a new line; while an input method is composing, ↩ belongs to
//  it. Files dropped or pasted onto the field are attached, not inserted.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AssistantComposer: View {
    @ObservedObject var assistant: AssistantViewModel
    @Binding var text: String
    var placeholder = "问问 BoxJS 的任何事，或让它直接去做…"
    /// Bump to put the cursor in the field.
    var focusToken = 0
    var compact = false
    /// Called with the text when ↩ or the send button is pressed and there is something to send.
    let send: (String) -> Void

    @EnvironmentObject private var toastManager: ToastManager
    @Environment(\.accentPalette) private var palette
    @State private var focused = false
    @State private var textHeight: CGFloat = 18

    private var lineHeight: CGFloat { 17 }
    private var minHeight: CGFloat { compact ? lineHeight * 2 + 4 : lineHeight + 4 }
    private var maxHeight: CGFloat { lineHeight * 9 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !assistant.pendingAttachments.isEmpty || assistant.importingAttachments > 0 {
                AssistantFileRow(
                    files: assistant.pendingAttachments,
                    url: { assistant.fileURL(for: $0) },
                    remove: { assistant.removePendingAttachment($0) },
                    importing: assistant.importingAttachments
                )
                .padding(.top, 2)
            }
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                ComposerTextView(
                    text: $text,
                    height: $textHeight,
                    focused: $focused,
                    focusToken: focusToken,
                    placeholder: placeholder,
                    submit: submit,
                    attachFiles: { urls in
                        Task { AssistantActions.report(await assistant.attachFiles(urls), toast: toastManager) }
                    },
                    attachProviders: { providers in
                        AssistantActions.attach(providers, to: assistant, toast: toastManager)
                    }
                )
                .frame(height: min(max(textHeight, minHeight), maxHeight))
            }
            HStack(spacing: 8) {
                Button {
                    AssistantActions.chooseFiles(for: assistant, toast: toastManager)
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Fixed label colours, not the hierarchical styles, which go vibrant
                // (and faint) over the run detail's inspector.
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .disabled(attachmentRoom <= 0)
                .help("添加文件 (⇧⌘A)")
                .accessibilityLabel("添加文件")

                Text("↩ 发送 · ⇧↩ 换行")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if assistant.isRunning {
                    Button(action: assistant.stop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            .frame(width: 28, height: 28)
                            .background(Color.primary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("停止回答")
                    .accessibilityLabel("停止")
                } else {
                    Button(action: submit) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(canSend ? palette.onFill : Color(nsColor: .tertiaryLabelColor))
                            .frame(width: 28, height: 28)
                            .background(canSend ? palette.fill : Color(nsColor: .quaternaryLabelColor), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("发送 (↩)")
                    .accessibilityLabel("发送")
                }
            }
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 8))
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(focused ? palette.fill : Color(nsColor: .separatorColor), lineWidth: focused ? 1 : 0.5)
        }
        .background {
            if focused {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.focusRing, lineWidth: 3)
                    .padding(-1.5)
            }
        }
        .animation(.easeOut(duration: 0.12), value: focused)
    }

    private var attachmentRoom: Int {
        AssistantViewModel.maxAttachments - assistant.pendingAttachments.count - assistant.importingAttachments
    }

    private var canSend: Bool {
        assistant.canSend && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !assistant.pendingAttachments.isEmpty)
    }

    private func submit() {
        guard canSend else {
            if assistant.isRunning { NSSound.beep() }
            return
        }
        send(text)
    }
}

// MARK: - Text view

/// An `NSTextView` that grows with its text (the SwiftUI side caps the height
/// and the view scrolls beyond it).
private struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    var focusToken: Int
    var placeholder: String
    var submit: () -> Void
    var attachFiles: ([URL]) -> Void
    var attachProviders: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerNSTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel(placeholder)
        textView.string = text

        let coordinator = context.coordinator
        textView.onFocusChange = { [weak coordinator] isFocused in coordinator?.setFocused(isFocused) }
        textView.onWidthChange = { [weak coordinator] in coordinator?.measure() }
        textView.onFiles = { [weak coordinator] urls in coordinator?.parent.attachFiles(urls) }
        textView.onProviders = { [weak coordinator] providers in coordinator?.parent.attachProviders(providers) }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        coordinator.textView = textView
        coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async { coordinator.measure() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            coordinator.measure()
        }
        textView.setAccessibilityLabel(placeholder)
        if coordinator.lastFocusToken != focusToken {
            coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: ComposerNSTextView?
        var lastFocusToken = 0

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            measure()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    parent.submit()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // esc would open the completion list; leave it to the window.
                return true
            default:
                return false
            }
        }

        func setFocused(_ isFocused: Bool) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.focused != isFocused else { return }
                self.parent.focused = isFocused
            }
        }

        /// The laid-out text's height, reported to SwiftUI.
        func measure() {
            guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
            layout.ensureLayout(for: container)
            let used = ceil(layout.usedRect(for: container).height + textView.textContainerInset.height * 2)
            DispatchQueue.main.async { [weak self] in
                guard let self, abs(self.parent.height - used) > 0.5 else { return }
                self.parent.height = used
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?
    var onWidthChange: (() -> Void)?
    var onFiles: (([URL]) -> Void)?
    var onProviders: (([NSItemProvider]) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { onWidthChange?() }
    }

    /// Files and images become attachments; text is pasted as plain text.
    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let urls = Self.fileURLs(on: board), !urls.isEmpty {
            onFiles?(urls)
            return
        }
        if board.string(forType: .string) == nil, let providers = Self.imageProviders(on: board), !providers.isEmpty {
            onProviders?(providers)
            return
        }
        pasteAsPlainText(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        if let urls = Self.fileURLs(on: board), !urls.isEmpty {
            onFiles?(urls)
            return true
        }
        if board.string(forType: .string) == nil, let providers = Self.imageProviders(on: board), !providers.isEmpty {
            onProviders?(providers)
            return true
        }
        return super.performDragOperation(sender)
    }

    private static func fileURLs(on board: NSPasteboard) -> [URL]? {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    }

    /// Bare image data (a screenshot copied to the clipboard, an image dragged from a browser).
    private static func imageProviders(on board: NSPasteboard) -> [NSItemProvider]? {
        let types: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]
        return board.pasteboardItems?.compactMap { item -> NSItemProvider? in
            guard let type = item.availableType(from: types), let data = item.data(forType: type) else { return nil }
            let provider = NSItemProvider(item: data as NSData, typeIdentifier: type.rawValue)
            provider.suggestedName = "粘贴的图片"
            return provider
        }
    }
}
