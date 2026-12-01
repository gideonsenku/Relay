//
//  AssistantMarkdown.swift
//  RelayMac
//
//  Model replies on the Mac: `MarkdownParser` blocks (shared with iOS) drawn
//  with system text styles, inline syntax through `AttributedString(markdown:)`,
//  and fenced code in `AssistantCodeBlock` (highlighted by the shared
//  `CodeHighlighter`, with a copy button).
//

import AppKit
import SwiftUI

struct AssistantMarkdown: View, Equatable {
    let text: String
    /// While streaming, a code block whose fence is still open is not highlighted.
    var isStreaming = false
    var fontSize: CGFloat = 13

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.isStreaming == rhs.isStreaming && lhs.fontSize == rhs.fontSize
    }

    var body: some View {
        MarkdownBlocks(blocks: MarkdownParser.parse(text), style: Style(fontSize: fontSize, isStreaming: isStreaming), depth: 0)
    }

    struct Style: Equatable {
        var fontSize: CGFloat
        var isStreaming: Bool

        func headingSize(_ level: Int) -> CGFloat {
            switch level {
            case 1: return fontSize + 5
            case 2: return fontSize + 3
            case 3: return fontSize + 1.5
            default: return fontSize + 0.5
            }
        }
    }
}

private struct MarkdownBlocks: View {
    let blocks: [MarkdownBlock]
    let style: AssistantMarkdown.Style
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, style: style, depth: depth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let style: AssistantMarkdown.Style
    let depth: Int

    @Environment(\.accentPalette) private var palette

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(AssistantInline.attributed(text, fontSize: style.headingSize(level), link: palette.text))
                .font(.system(size: style.headingSize(level), weight: level <= 2 ? .bold : .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 4 : 2)
                .textSelection(.enabled)

        case .paragraph(let text):
            Text(AssistantInline.attributed(text, fontSize: style.fontSize, link: palette.text))
                .font(.system(size: style.fontSize))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .code(let language, let code, let closed):
            AssistantCodeBlock(language: language, code: code, highlights: closed || !style.isStreaming)

        case .list(let list):
            AnyView(MarkdownListView(list: list, style: style, depth: depth))

        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.tertiary)
                    .frame(width: 3)
                AnyView(MarkdownBlocks(blocks: blocks, style: style, depth: depth))
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .table(let table):
            MarkdownTableView(table: table, style: style)

        case .rule:
            Divider().padding(.vertical, 2)
        }
    }
}

// MARK: - Lists

private struct MarkdownListView: View {
    let list: MarkdownList
    let style: AssistantMarkdown.Style
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(index: index, item: item)
                        .frame(minWidth: list.ordered ? 18 : 10, alignment: .trailing)
                    AnyView(MarkdownBlocks(blocks: item.blocks, style: style, depth: depth + 1))
                }
            }
        }
    }

    @ViewBuilder
    private func marker(index: Int, item: MarkdownListItem) -> some View {
        if let done = item.task {
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .font(.system(size: style.fontSize - 1))
                .foregroundStyle(done ? AnyShapeStyle(.accentText) : AnyShapeStyle(.secondary))
        } else if list.ordered {
            Text("\(list.start + index).")
                .font(.system(size: style.fontSize).monospacedDigit())
                .foregroundStyle(.secondary)
        } else {
            Text(["•", "◦", "▪︎"][depth % 3])
                .font(.system(size: style.fontSize, weight: .bold))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Tables

/// Each column gets a fixed width — its longest cell, or less when the table
/// would not fit and the column is among the longest — so cells wrap inside a
/// known width and every row is as tall as its tallest cell. (Inside the
/// horizontal scroll view a cell has no width to wrap at otherwise: the grid
/// measured one line and drew several, overlapping the rows below.)
private struct MarkdownTableView: View {
    let table: MarkdownTable
    let style: AssistantMarkdown.Style

    /// The columns fitted to the width the table gets; nil until the first layout.
    @State private var fitted: Fit?

    private struct Fit: Equatable {
        let natural: [CGFloat]
        let widths: [CGFloat]
    }

    nonisolated private static let cellPadding: CGFloat = 9
    private static let minColumn: CGFloat = 48
    /// Long columns are never squeezed below this; the table scrolls instead.
    nonisolated private static let minWrappedColumn: CGFloat = 150
    /// Before the width is known (first layout).
    private static let defaultCap: CGFloat = 280

    var body: some View {
        let natural = Self.naturalWidths(table, size: style.fontSize - 1)
        // A fit made for an earlier version of the table (a reply still streaming in) doesn't count.
        let widths = fitted?.natural == natural ? fitted!.widths : natural.map { min($0, Self.defaultCap) }
        ScrollView(.horizontal) {
            // Top-aligned, so a short cell sits on the first line of a wrapped neighbour.
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                row(table.header, isHeader: true, widths: widths)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in
                    Divider()
                    row(cells, isHeader: false, widths: widths)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // Widths, not the width: resizing redraws the table only when its columns change.
        .onGeometryChange(for: Fit.self) { Fit(natural: natural, widths: Self.fit(natural, into: $0.size.width)) } action: { fitted = $0 }
    }

    private struct CacheKey: Hashable {
        let table: MarkdownTable
        let size: CGFloat
    }

    /// Measured once per table (a transcript redraws its tables while a reply streams in).
    private static var naturalCache: [CacheKey: [CGFloat]] = [:]

    /// Each column's longest cell on one line.
    private static func naturalWidths(_ table: MarkdownTable, size: CGFloat) -> [CGFloat] {
        let key = CacheKey(table: table, size: size)
        if let cached = naturalCache[key] { return cached }
        let natural: [CGFloat] = (0..<table.header.count).map { column in
            var widest = textWidth(table.header[column], size: size, bold: true)
            for cells in table.rows where column < cells.count {
                widest = max(widest, textWidth(cells[column], size: size, bold: false))
            }
            return max(minColumn, widest)
        }
        if naturalCache.count > 64 { naturalCache.removeAll() }
        naturalCache[key] = natural
        return natural
    }

    /// The natural widths if they fit, otherwise a cap that only the longest
    /// columns hit, so the short ones stay whole.
    nonisolated private static func fit(_ natural: [CGFloat], into available: CGFloat) -> [CGFloat] {
        let count = natural.count
        guard count > 0, available > 0 else { return natural }
        let room = available - CGFloat(count) * cellPadding * 2 - 2
        guard natural.reduce(0, +) > room else { return natural }
        // Water-filling: columns narrower than an even share keep their width; the rest share what's left.
        var remaining = room
        var left = CGFloat(count)
        var cap = room / left
        for width in natural.sorted() {
            if width <= remaining / left {
                remaining -= width
                left -= 1
            } else {
                cap = remaining / left
                break
            }
        }
        cap = max(cap, minWrappedColumn)
        return natural.map { min($0, cap) }
    }

    /// One-line width of a cell as drawn (inline Markdown removed), with slack for code spans.
    private static func textWidth(_ cell: String, size: CGFloat, bold: Bool) -> CGFloat {
        let plain = String(AssistantInline.attributed(cell, fontSize: size, link: nil).characters)
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        let width = (plain as NSString).size(withAttributes: [.font: font]).width
        let slack: CGFloat = cell.contains("`") ? plain.count < 24 ? 8 : 16 : 2
        return ceil(width + slack)
    }

    private func row(_ cells: [String], isHeader: Bool, widths: [CGFloat]) -> some View {
        GridRow {
            ForEach(0..<table.header.count, id: \.self) { column in
                let cell = column < cells.count ? cells[column] : ""
                Text(AssistantInline.attributed(cell, fontSize: style.fontSize - 1, link: nil))
                    .font(.system(size: style.fontSize - 1, weight: isHeader ? .semibold : .regular))
                    .multilineTextAlignment(alignment(column).text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: column < widths.count ? widths[column] : Self.defaultCap, alignment: alignment(column).frame)
                    .padding(.horizontal, Self.cellPadding)
                    .padding(.vertical, 5)
                    .gridColumnAlignment(alignment(column).horizontal)
                    .textSelection(.enabled)
            }
        }
        .background(isHeader ? Color.primary.opacity(0.05) : Color.clear)
    }

    private func alignment(_ column: Int) -> (text: TextAlignment, frame: Alignment, horizontal: HorizontalAlignment) {
        switch column < table.alignments.count ? table.alignments[column] : .leading {
        case .leading: return (.leading, .leading, .leading)
        case .center: return (.center, .center, .center)
        case .trailing: return (.trailing, .trailing, .trailing)
        }
    }
}

// MARK: - Inline

enum AssistantInline {
    private static let options = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false,
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    /// Inline code on a faint fill, links in the theme's text colour.
    static func attributed(_ text: String, fontSize: CGFloat, link: Color?) -> AttributedString {
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        var codeRanges: [Range<AttributedString.Index>] = []
        var linkRanges: [Range<AttributedString.Index>] = []
        for run in result.runs {
            if run.inlinePresentationIntent?.contains(.code) == true { codeRanges.append(run.range) }
            if run.link != nil { linkRanges.append(run.range) }
        }
        for range in codeRanges {
            result[range].font = .system(size: fontSize * 0.92, design: .monospaced)
            result[range].backgroundColor = Color.primary.opacity(0.07)
        }
        for range in linkRanges {
            if let link { result[range].foregroundColor = link }
            result[range].underlineStyle = .single
        }
        return result
    }
}

// MARK: - Code

/// A fenced code block: language, 拷贝, horizontal scrolling, highlighting once
/// the fence has closed.
struct AssistantCodeBlock: View {
    let language: String?
    let code: String
    var highlights = true
    /// Lines shown before the block scrolls vertically too (tool arguments and
    /// results can be long); `nil` shows every line.
    var maxLines: Int?

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: AttributedString?
    @State private var copied = false

    private static let fontSize: CGFloat = 12
    private static let lineHeight: CGFloat = 16.3

    private var lineCount: Int { code.reduce(1) { $1 == "\n" ? $0 + 1 : $0 } }

    private func body(of text: some View) -> some View {
        text
            .font(.system(size: Self.fontSize, design: .monospaced))
            .lineSpacing(2)
            .fixedSize()
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let maxLines, lineCount > maxLines {
                ScrollView([.horizontal, .vertical]) { body(of: codeText) }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: CGFloat(maxLines) * Self.lineHeight + 18)
            } else {
                ScrollView(.horizontal) { body(of: codeText) }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .background(Self.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .task(id: highlightKey) {
            guard highlights else {
                highlighted = nil
                return
            }
            highlighted = await CodeHighlighter.shared.highlight(code, language: language, dark: colorScheme == .dark)
        }
    }

    /// A step off the pane it sits on, in both appearances.
    static let background = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.972, green: 0.975, blue: 0.98, alpha: 1)
    })

    private var highlightKey: String {
        "\(highlights)|\(colorScheme == .dark)|\(language ?? "")|\(code.count)|\(code.hashValue)"
    }

    @ViewBuilder
    private var codeText: some View {
        if let highlighted {
            Text(highlighted)
        } else {
            Text(code.isEmpty ? " " : code)
                .foregroundStyle(.primary.opacity(0.85))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(CodeHighlighter.displayName(for: language))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(action: copy) {
                Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("拷贝代码")
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }

    private func copy() {
        PlatformBridge.copyToPasteboard(code)
        withAnimation(.easeInOut(duration: 0.15)) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(.easeInOut(duration: 0.15)) { copied = false }
        }
    }
}
