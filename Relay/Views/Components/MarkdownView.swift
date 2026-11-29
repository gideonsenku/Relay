//
//  MarkdownView.swift
//  Relay
//
//  Renders `MarkdownParser` blocks in SwiftUI. Inline syntax (bold, italic, code,
//  links, strikethrough) goes through `AttributedString(markdown:)`.
//

import SwiftUI

struct MarkdownView: View, Equatable {
    let text: String
    /// While streaming, a code block whose fence is still open is not highlighted.
    var isStreaming = false
    var fontSize: CGFloat = 15

    var body: some View {
        MarkdownBlocksView(blocks: MarkdownParser.parse(text), style: MarkdownStyle(fontSize: fontSize, isStreaming: isStreaming), depth: 0)
    }
}

struct MarkdownStyle: Equatable {
    var fontSize: CGFloat
    var isStreaming: Bool

    func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return fontSize + 6
        case 2: return fontSize + 4
        case 3: return fontSize + 2
        default: return fontSize + 1
        }
    }
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let style: MarkdownStyle
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, style: style, depth: depth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let style: MarkdownStyle
    let depth: Int

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownInline.attributed(text, fontSize: style.headingSize(level)))
                .font(.system(size: style.headingSize(level), weight: level <= 2 ? .bold : .semibold))
                .foregroundColor(.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 4 : 2)
                .textSelection(.enabled)

        case .paragraph(let text):
            Text(MarkdownInline.attributed(text, fontSize: style.fontSize))
                .font(.system(size: style.fontSize))
                .foregroundColor(.textPrimary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .code(let language, let code, let closed):
            CodeBlockView(language: language, code: code, highlights: closed || !style.isStreaming)

        case .list(let list):
            AnyView(MarkdownListView(list: list, style: style, depth: depth))

        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.45))
                    .frame(width: 3)
                AnyView(MarkdownBlocksView(blocks: blocks, style: style, depth: depth))
                    .opacity(0.8)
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
    let style: MarkdownStyle
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(index: index, item: item)
                        .frame(minWidth: list.ordered ? 20 : 12, alignment: .trailing)
                    AnyView(MarkdownBlocksView(blocks: item.blocks, style: style, depth: depth + 1))
                }
            }
        }
    }

    @ViewBuilder
    private func marker(index: Int, item: MarkdownListItem) -> some View {
        if let done = item.task {
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .font(.system(size: style.fontSize - 1))
                .foregroundColor(done ? .accentColor : .secondary)
        } else if list.ordered {
            Text("\(list.start + index).")
                .font(.system(size: style.fontSize).monospacedDigit())
                .foregroundColor(.secondary)
        } else {
            Text(["•", "◦", "▪︎"][depth % 3])
                .font(.system(size: style.fontSize, weight: .bold))
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Tables

private struct MarkdownTableView: View {
    let table: MarkdownTable
    let style: MarkdownStyle

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                row(table.header, isHeader: true)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, cells in
                    Divider()
                    row(cells, isHeader: false)
                        .background(index % 2 == 1 ? Color.primary.opacity(0.03) : Color.clear)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    /// Column widths from the longest cell, so columns line up on every iOS version.
    private var widths: [CGFloat] {
        (0..<table.header.count).map { column in
            let cells = [table.header[column]] + table.rows.map { column < $0.count ? $0[column] : "" }
            let longest = cells.map(Self.displayWidth).max() ?? 4
            return min(max(longest * style.fontSize * 0.58 + 20, 56), 260)
        }
    }

    /// Wide (CJK) characters count double.
    private static func displayWidth(_ text: String) -> CGFloat {
        CGFloat(text.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) })
    }

    private func row(_ cells: [String], isHeader: Bool) -> some View {
        let widths = self.widths
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                Text(MarkdownInline.attributed(cell, fontSize: style.fontSize - 1))
                    .font(.system(size: style.fontSize - 1, weight: isHeader ? .semibold : .regular))
                    .foregroundColor(.textPrimary)
                    .multilineTextAlignment(alignment(column).text)
                    .frame(width: column < widths.count ? widths[column] : 80, alignment: alignment(column).frame)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(isHeader ? Color.primary.opacity(0.05) : Color.clear)
    }

    private func alignment(_ column: Int) -> (text: TextAlignment, frame: Alignment) {
        switch column < table.alignments.count ? table.alignments[column] : .leading {
        case .leading: return (.leading, .leading)
        case .center: return (.center, .center)
        case .trailing: return (.trailing, .trailing)
        }
    }
}

// MARK: - Inline

enum MarkdownInline {
    private static let options = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false,
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    static func attributed(_ text: String, fontSize: CGFloat) -> AttributedString {
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        var codeRanges: [Range<AttributedString.Index>] = []
        var linkRanges: [Range<AttributedString.Index>] = []
        for run in result.runs {
            if run.inlinePresentationIntent?.contains(.code) == true { codeRanges.append(run.range) }
            if run.link != nil { linkRanges.append(run.range) }
        }
        for range in codeRanges {
            result[range].font = .system(size: fontSize * 0.9, design: .monospaced)
            result[range].backgroundColor = .inlineCodeBackground
        }
        for range in linkRanges {
            result[range].foregroundColor = .accentColor
            result[range].underlineStyle = .single
        }
        return result
    }
}
