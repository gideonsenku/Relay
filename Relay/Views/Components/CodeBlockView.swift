//
//  CodeBlockView.swift
//  Relay
//
//  A fenced code block: language label, copy button, horizontal scrolling and syntax
//  highlighting (highlight.js through HighlighterSwift). Relay for Mac shares only
//  `CodeHighlighter`; its block view is `AssistantCodeBlock`.
//

import Highlighter
import SwiftUI
#if canImport(UIKit)
import UIKit

struct CodeBlockView: View {
    let language: String?
    let code: String
    /// False while the block is still streaming: highlighting waits for the fence to
    /// close instead of re-running on every delta.
    var highlights = true

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: AttributedString?
    @State private var copied = false

    private static let fontSize: CGFloat = 12.5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.5)
            ScrollView(.horizontal, showsIndicators: false) {
                codeText
                    .font(.system(size: Self.fontSize, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
        .background(Color.codeBlockBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .task(id: highlightKey) {
            guard highlights else {
                highlighted = nil
                return
            }
            highlighted = await CodeHighlighter.shared.highlight(code, language: language, dark: colorScheme == .dark)
        }
    }

    private var highlightKey: String {
        "\(highlights)|\(colorScheme == .dark)|\(language ?? "")|\(code.count)|\(code.hashValue)"
    }

    @ViewBuilder
    private var codeText: some View {
        if let highlighted {
            Text(highlighted)
        } else {
            Text(code.isEmpty ? " " : code)
                .foregroundColor(.primary.opacity(0.85))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(CodeHighlighter.displayName(for: language))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
            Spacer(minLength: 8)
            Button {
                FilePresenter.share(text: code, named: CodeHighlighter.fileName(for: language))
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分享代码")
            Button(action: copy) {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    Text(copied ? "已复制" : "复制")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(copied ? .green : .secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制代码")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func copy() {
        UIPasteboard.general.string = code
        Vibration.light.vibrate()
        withAnimation(.easeInOut(duration: 0.15)) { copied = true }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeInOut(duration: 0.15)) { copied = false }
        }
    }
}

extension Color {
    /// Code block fill: a step off the card it sits on, in both appearances.
    static let codeBlockBackground = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.11, alpha: 1)
            : UIColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1)
    })

    static let inlineCodeBackground = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.12)
            : UIColor(white: 0, alpha: 0.06)
    })
}
#else
import AppKit
#endif

// MARK: - Highlighter

/// Highlights code off the main thread. `JSContext` is not thread-safe, so the
/// highlighter lives on one serial queue; results are cached.
final class CodeHighlighter: @unchecked Sendable {
    static let shared = CodeHighlighter()

    private let queue = DispatchQueue(label: "com.relay.code-highlighter", qos: .userInitiated)
    private var highlighter: Highlighter?
    private var loaded = false
    private var currentTheme: String?
    private var languages: Set<String> = []
    private let cache = NSCache<NSString, CachedResult>()

    private final class CachedResult {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let aliases: [String: String] = [
        "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript", "node": "javascript",
        "ts": "typescript", "tsx": "typescript",
        "sh": "bash", "shell": "bash", "zsh": "bash", "console": "bash", "shellscript": "bash",
        "py": "python", "python3": "python", "rb": "ruby", "kt": "kotlin", "rs": "rust",
        "yml": "yaml", "json5": "json", "jsonc": "json", "html": "xml", "xhtml": "xml", "plist": "xml", "svg": "xml",
        "objc": "objectivec", "objective-c": "objectivec", "c++": "cpp", "cc": "cpp", "hpp": "cpp", "h": "c",
        "cs": "csharp", "c#": "csharp", "md": "markdown", "golang": "go", "conf": "ini", "toml": "ini",
        "dockerfile": "dockerfile", "docker": "dockerfile", "ps1": "powershell", "pwsh": "powershell",
        "surge": "ini", "loon": "ini", "quanx": "ini", "qx": "ini",
    ]

    private static let plainLanguages: Set<String> = ["text", "plain", "plaintext", "txt", "log", "output", "none"]

    /// A file name for sharing a block in `language`.
    static func fileName(for language: String?) -> String {
        let ext: String
        switch (language ?? "").lowercased() {
        case "javascript", "js", "jsx", "node": ext = "js"
        case "typescript", "ts": ext = "ts"
        case "json", "jsonc": ext = "json"
        case "python", "py": ext = "py"
        case "shell", "sh", "bash", "zsh": ext = "sh"
        case "yaml", "yml": ext = "yaml"
        case "markdown", "md": ext = "md"
        case "html", "xml", "css", "swift", "ini", "toml", "csv", "sql", "plist": ext = language!.lowercased()
        case "conf", "surge", "loon", "quanx", "shadowrocket": ext = "conf"
        default: ext = "txt"
        }
        return "snippet.\(ext)"
    }

    static func displayName(for language: String?) -> String {
        guard let language, !language.isEmpty else { return "code" }
        return language
    }

    func highlight(_ code: String, language: String?, dark: Bool) async -> AttributedString? {
        guard let language = language?.lowercased(), !Self.plainLanguages.contains(language),
              !code.isEmpty, code.utf8.count < 200_000 else { return nil }
        let resolved = Self.aliases[language] ?? language
        let key = "\(dark)|\(resolved)|\(code)"
        if let cached = cache.object(forKey: key as NSString) { return cached.value }

        return await withCheckedContinuation { continuation in
            queue.async {
                let result = self.render(code, language: resolved, dark: dark)
                if let result { self.cache.setObject(CachedResult(result), forKey: key as NSString) }
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs on `queue`.
    private func render(_ code: String, language: String, dark: Bool) -> AttributedString? {
        if !loaded {
            loaded = true
            highlighter = Highlighter()
            highlighter?.ignoreIllegals = true
            languages = Set(highlighter?.supportedLanguages() ?? [])
        }
        guard let highlighter, languages.contains(language) else { return nil }

        let theme = dark ? "atom-one-dark" : "atom-one-light"
        if currentTheme != theme {
            highlighter.setTheme(theme, withFont: "Menlo-Regular", ofSize: 12.5)
            currentTheme = theme
        }
        guard let rendered = highlighter.highlight(code, as: language) else { return nil }

        // Only colors and weight are carried over; the view sets the font and size.
        var result = AttributedString()
        let full = NSRange(location: 0, length: rendered.length)
        rendered.enumerateAttributes(in: full) { attributes, range, _ in
            var piece = AttributedString(rendered.attributedSubstring(from: range).string)
            #if canImport(UIKit)
            if let color = attributes[.foregroundColor] as? UIColor {
                piece.foregroundColor = Color(color)
            }
            let bold = (attributes[.font] as? UIFont)?.fontDescriptor.symbolicTraits.contains(.traitBold) == true
            #else
            if let color = attributes[.foregroundColor] as? NSColor {
                piece.foregroundColor = Color(nsColor: color)
            }
            let bold = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true
            #endif
            if bold {
                piece.font = .system(size: 12.5, weight: .semibold, design: .monospaced)
            }
            result += piece
        }
        return result
    }
}
