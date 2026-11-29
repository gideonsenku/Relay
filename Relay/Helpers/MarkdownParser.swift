//
//  MarkdownParser.swift
//  Relay
//
//  Block-level Markdown (CommonMark/GFM subset) for model replies: headings,
//  paragraphs, fenced code, nested lists and task lists, block quotes, tables and
//  rules. Inline syntax is left in the text for `AttributedString(markdown:)`.
//
//  Built for streaming: an unclosed code fence is a code block that is still being
//  written, never a paragraph full of backticks. Foundation-only.
//

import Foundation

enum MarkdownBlock: Hashable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `closed` is false while the closing fence has not arrived yet.
    case code(language: String?, code: String, closed: Bool)
    case list(MarkdownList)
    case quote([MarkdownBlock])
    case table(MarkdownTable)
    case rule
}

struct MarkdownList: Hashable {
    var ordered: Bool
    var start: Int
    var items: [MarkdownListItem]
}

struct MarkdownListItem: Hashable {
    /// `nil` for a plain item; otherwise whether the task box is ticked.
    var task: Bool?
    var blocks: [MarkdownBlock]
}

struct MarkdownTable: Hashable {
    enum Alignment: Hashable {
        case leading
        case center
        case trailing
    }

    var header: [String]
    var alignments: [Alignment]
    var rows: [[String]]
}

enum MarkdownParser {
    static func parse(_ text: String) -> [MarkdownBlock] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n").map(expandLeadingTabs)
        return parseBlocks(lines[...])
    }

    // MARK: - Blocks

    private static func parseBlocks(_ lines: ArraySlice<String>) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        var i = lines.startIndex
        while i < lines.endIndex {
            let line = lines[i]
            if isBlank(line) {
                flushParagraph()
                i += 1
                continue
            }
            let indent = leadingSpaces(line)
            let content = String(line.dropFirst(indent))

            if indent < 4 {
                if let fence = fenceOpening(content) {
                    flushParagraph()
                    var code: [String] = []
                    var j = i + 1
                    var closed = false
                    while j < lines.endIndex {
                        if isFenceClose(lines[j], fence: fence) {
                            closed = true
                            break
                        }
                        code.append(removingIndent(lines[j], upTo: indent))
                        j += 1
                    }
                    blocks.append(.code(language: fence.language, code: code.joined(separator: "\n"), closed: closed))
                    i = closed ? j + 1 : j
                    continue
                }
                if let heading = atxHeading(content) {
                    flushParagraph()
                    blocks.append(.heading(level: heading.level, text: heading.text))
                    i += 1
                    continue
                }
                if !paragraph.isEmpty, isSetextUnderline(content) {
                    blocks.append(.heading(level: 1, text: paragraph.joined(separator: " ")))
                    paragraph.removeAll()
                    i += 1
                    continue
                }
                if isRule(content) {
                    flushParagraph()
                    blocks.append(.rule)
                    i += 1
                    continue
                }
                if content.hasPrefix(">") {
                    flushParagraph()
                    let (quoted, next) = collectQuote(lines, from: i)
                    blocks.append(.quote(parseBlocks(quoted[...])))
                    i = next
                    continue
                }
                if listMarker(line) != nil {
                    flushParagraph()
                    let (list, next) = parseList(lines, from: i)
                    blocks.append(.list(list))
                    i = next
                    continue
                }
                if content.contains("|"), i + 1 < lines.endIndex,
                   let alignments = tableDelimiter(lines[i + 1]) {
                    let header = tableCells(content)
                    if header.count == alignments.count {
                        flushParagraph()
                        var rows: [[String]] = []
                        var j = i + 2
                        while j < lines.endIndex, !isBlank(lines[j]), lines[j].contains("|") {
                            rows.append(fitted(tableCells(lines[j]), count: header.count))
                            j += 1
                        }
                        blocks.append(.table(MarkdownTable(header: header, alignments: alignments, rows: rows)))
                        i = j
                        continue
                    }
                }
            }

            paragraph.append(trimmingTrailingSpaces(content))
            i += 1
        }
        flushParagraph()
        return blocks
    }

    // MARK: - Code fences

    private struct Fence {
        let character: Character
        let length: Int
        let language: String?
    }

    private static func fenceOpening(_ content: String) -> Fence? {
        guard let first = content.first, first == "`" || first == "~" else { return nil }
        let length = content.prefix { $0 == first }.count
        guard length >= 3 else { return nil }
        let info = content.dropFirst(length).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        let language = info.split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first
            .map { String($0).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }
        return Fence(character: first, length: length, language: language)
    }

    private static func isFenceClose(_ line: String, fence: Fence) -> Bool {
        let indent = leadingSpaces(line)
        guard indent < 4 else { return false }
        let content = line.dropFirst(indent)
        let length = content.prefix { $0 == fence.character }.count
        guard length >= fence.length else { return false }
        return content.dropFirst(length).allSatisfy { $0 == " " || $0 == "\t" }
    }

    // MARK: - Headings and rules

    private static func atxHeading(_ content: String) -> (level: Int, text: String)? {
        let level = content.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = content.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Optional closing sequence: `## Title ##`.
        if let range = text.range(of: "\\s+#+$", options: .regularExpression) {
            text.removeSubrange(range)
        } else if text.allSatisfy({ $0 == "#" }) {
            text = ""
        }
        return (level, text)
    }

    /// `===` under a paragraph. A `---` underline is read as a rule instead: in model
    /// output it nearly always is one.
    private static func isSetextUnderline(_ content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.allSatisfy { $0 == "=" }
    }

    private static func isRule(_ content: String) -> Bool {
        let compact = content.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    // MARK: - Quotes

    private static func collectQuote(_ lines: ArraySlice<String>, from start: Int) -> ([String], Int) {
        var quoted: [String] = []
        var j = start
        while j < lines.endIndex {
            let line = lines[j]
            let indent = leadingSpaces(line)
            let content = line.dropFirst(indent)
            if indent < 4, content.hasPrefix(">") {
                var rest = content.dropFirst()
                if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                quoted.append(String(rest))
            } else if !isBlank(line), let last = quoted.last, !isBlank(last), !startsBlock(String(content)) {
                // Lazy continuation of the quoted paragraph.
                quoted.append(String(content))
            } else {
                break
            }
            j += 1
        }
        return (quoted, j)
    }

    // MARK: - Lists

    private struct ListMarker {
        let ordered: Bool
        let number: Int
        let indent: Int
        /// Column where the item's content starts.
        let contentOffset: Int
        let content: String
    }

    private static func listMarker(_ line: String) -> ListMarker? {
        let indent = leadingSpaces(line)
        guard indent < 4 else { return nil }
        let rest = Substring(line.dropFirst(indent))
        guard let first = rest.first else { return nil }

        let ordered: Bool
        let number: Int
        let markerWidth: Int
        if first == "-" || first == "*" || first == "+" {
            ordered = false
            number = 1
            markerWidth = 1
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count) else { return nil }
            let delimiter = rest.dropFirst(digits.count).first
            guard delimiter == "." || delimiter == ")" else { return nil }
            ordered = true
            number = Int(digits) ?? 1
            markerWidth = digits.count + 1
        }

        let afterMarker = rest.dropFirst(markerWidth)
        if afterMarker.isEmpty {
            return ListMarker(ordered: ordered, number: number, indent: indent,
                              contentOffset: indent + markerWidth + 1, content: "")
        }
        guard afterMarker.first == " " || afterMarker.first == "\t" else { return nil }
        let spaces = afterMarker.prefix { $0 == " " }.count
        // Five or more spaces would make the content indented code; keep one.
        let gap = spaces > 4 ? 1 : max(spaces, 1)
        let content = String(afterMarker.dropFirst(gap))
        return ListMarker(ordered: ordered, number: number, indent: indent,
                          contentOffset: indent + markerWidth + gap, content: content)
    }

    private static func parseList(_ lines: ArraySlice<String>, from start: Int) -> (MarkdownList, Int) {
        guard let first = listMarker(lines[start]) else {
            return (MarkdownList(ordered: false, start: 1, items: []), start + 1)
        }
        var itemLines: [[String]] = []
        var current: [String] = [first.content]
        var currentMarker = first
        var sawBlank = false
        var j = start + 1

        while j < lines.endIndex {
            let line = lines[j]
            if isBlank(line) {
                current.append("")
                sawBlank = true
                j += 1
                continue
            }
            let indent = leadingSpaces(line)
            if let marker = listMarker(line), marker.ordered == first.ordered, indent < currentMarker.contentOffset,
               indent <= first.indent + 1 {
                itemLines.append(current)
                current = [marker.content]
                currentMarker = marker
                sawBlank = false
                j += 1
                continue
            }
            if indent >= currentMarker.contentOffset {
                current.append(String(line.dropFirst(currentMarker.contentOffset)))
                sawBlank = false
                j += 1
                continue
            }
            if indent > currentMarker.indent, indent >= 2 {
                // Under-indented nested content (`1. a` then `  - b`): still a child.
                current.append(String(line.dropFirst(indent)))
                sawBlank = false
                j += 1
                continue
            }
            if !sawBlank, !startsBlock(String(line.dropFirst(indent))) {
                // Lazy continuation of the item's paragraph.
                current.append(String(line.dropFirst(indent)))
                j += 1
                continue
            }
            break
        }
        itemLines.append(current)

        // Trailing blank lines belong to whatever follows the list.
        var end = j
        while end > start + 1, isBlank(lines[end - 1]) { end -= 1 }

        let items = itemLines.map { raw -> MarkdownListItem in
            var body = raw
            while let last = body.last, isBlank(last) { body.removeLast() }
            var task: Bool?
            if let head = body.first {
                let lower = head.lowercased()
                if lower.hasPrefix("[ ] ") || lower == "[ ]" {
                    task = false
                    body[0] = String(head.dropFirst(min(4, head.count)))
                } else if lower.hasPrefix("[x] ") || lower == "[x]" {
                    task = true
                    body[0] = String(head.dropFirst(min(4, head.count)))
                }
            }
            return MarkdownListItem(task: task, blocks: parseBlocks(body[...]))
        }
        return (MarkdownList(ordered: first.ordered, start: first.number, items: items), end)
    }

    /// Lines that start a new block rather than continuing a paragraph.
    private static func startsBlock(_ content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix(">") || trimmed.hasPrefix("#") || fenceOpening(trimmed) != nil
            || isRule(trimmed) || listMarker(trimmed) != nil
    }

    // MARK: - Tables

    private static func tableDelimiter(_ line: String) -> [MarkdownTable.Alignment]? {
        guard line.contains("-") else { return nil }
        let cells = tableCells(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            let core = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            switch (trimmed.hasPrefix(":"), trimmed.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.trailing)
            default: alignments.append(.leading)
            }
        }
        // A single column needs the pipes to be a table.
        if alignments.count == 1, !line.contains("|") { return nil }
        return alignments
    }

    /// Cells of a table row. `\|` is a literal pipe, as is a pipe inside a code span.
    private static func tableCells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }

        var cells: [String] = []
        var current = ""
        var inCode = false
        var escaped = false
        for character in text {
            if escaped {
                current.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
                continue
            }
            switch character {
            case "\\": escaped = true
            case "`":
                inCode.toggle()
                current.append(character)
            case "|" where !inCode:
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            default:
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func fitted(_ cells: [String], count: Int) -> [String] {
        if cells.count >= count { return Array(cells.prefix(count)) }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    // MARK: - Whitespace

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func leadingSpaces(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func removingIndent(_ line: String, upTo count: Int) -> String {
        String(line.dropFirst(min(count, leadingSpaces(line))))
    }

    private static func trimmingTrailingSpaces(_ text: String) -> String {
        var result = text
        while let last = result.last, last == " " || last == "\t" { result.removeLast() }
        return result
    }

    /// Tabs in the indentation count as four spaces, so nesting works either way.
    private static func expandLeadingTabs(_ line: String) -> String {
        guard line.hasPrefix("\t") || line.hasPrefix(" ") else { return line }
        var prefix = ""
        var rest = Substring(line)
        while let first = rest.first, first == " " || first == "\t" {
            if first == "\t" {
                prefix += String(repeating: " ", count: 4 - prefix.count % 4)
            } else {
                prefix += " "
            }
            rest = rest.dropFirst()
        }
        return prefix + rest
    }
}
