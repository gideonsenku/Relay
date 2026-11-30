//
//  MacLogViewerView.swift
//  RelayMac
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MacLogViewerView: View {
    @EnvironmentObject var toastManager: ToastManager

    @State private var logText: String = ""
    @State private var filter: String = ""
    @State private var selectedLevel: LogLevel?
    @State private var showClearConfirm: Bool = false

    private var filteredLines: [String] {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        let lines = logText
            .components(separatedBy: "\n")
            .filter { line in
                guard !line.isEmpty else { return false }
                if let level = selectedLevel, !line.contains("[\(level.rawValue)]") {
                    return false
                }
                if !needle.isEmpty, !line.localizedCaseInsensitiveContains(needle) {
                    return false
                }
                return true
            }
        return lines.reversed()
    }

    private var filteredText: String {
        filteredLines.joined(separator: "\n")
    }

    var body: some View {
        // Split and filter once per update; the log can run to thousands of lines.
        let lines = filteredLines
        VStack(alignment: .leading, spacing: 12) {
            filterBar
            tableCard(lines)
        }
        .navigationSubtitle("\(lines.count) 条")
        .searchable(text: $filter, placement: .toolbar, prompt: "搜索日志")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: refresh) {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .help("刷新")
                Menu {
                    Button("拷贝到剪贴板", systemImage: "doc.on.doc") {
                        PlatformBridge.copyToPasteboard(lines.joined(separator: "\n"))
                        toastManager.showToast(message: "已拷贝")
                    }
                    .disabled(lines.isEmpty)
                    Divider()
                    Button("保存为文件…", systemImage: "square.and.arrow.down", action: exportToFile)
                    Button("使用系统分享…", systemImage: "square.and.arrow.up", action: shareViaSystem)
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(logText.isEmpty)
                .help("导出日志")
                Button {
                    showClearConfirm = true
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .disabled(logText.isEmpty)
                .help("清空日志")
            }
        }
        .onAppear {
            refresh()
        }
        .confirmationDialog(
            "确认清空所有日志？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                LogManager.shared.clearLogs()
                logText = ""
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - Filter bar

    private var filterBar: some View {
        HStack(spacing: 8) {
            FilterChip(
                title: "全部",
                textColor: .white,
                fillStyle: .accent,
                isSelected: selectedLevel == nil
            ) {
                selectedLevel = nil
            }
            ForEach(LogLevel.allCases, id: \.rawValue) { level in
                let isOn = selectedLevel == level
                FilterChip(
                    title: level.displayTitle,
                    textColor: isOn ? .white : level.chipTextColor,
                    fillStyle: isOn ? .tint(level.accentTint) : .glass,
                    isSelected: isOn
                ) {
                    selectedLevel = isOn ? nil : level
                }
            }
            Spacer()
        }
    }

    // MARK: - Table

    private func tableCard(_ lines: [String]) -> some View {
        VStack(spacing: 0) {
            tableHeader
            if lines.isEmpty {
                ContentUnavailableView(
                    logText.isEmpty ? "暂无日志" : "无匹配日志",
                    systemImage: "doc.text",
                    description: Text(logText.isEmpty ? "应用运行时会在这里记录日志" : "尝试调整筛选或搜索条件")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            LogTableRow(line: line)
                            if index < lines.count - 1 {
                                Divider().foregroundStyle(Color.primary.opacity(0.06))
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var tableHeader: some View {
        HStack(spacing: 0) {
            Text("时间")
                .frame(width: 130, alignment: .leading)
            Text("级别")
                .frame(width: 70, alignment: .leading)
            Text("来源")
                .frame(width: 120, alignment: .leading)
            Text("消息")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.06))
    }

    // MARK: - Actions

    private func refresh() {
        logText = LogManager.shared.readLogs()
    }

    private func exportToFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText, .log]
        panel.nameFieldStringValue = defaultExportFilename
        panel.canCreateDirectories = true
        panel.message = "导出当前筛选后的日志"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try filteredText.write(to: url, atomically: true, encoding: .utf8)
            toastManager.showToast(message: "已导出")
        } catch {
            toastManager.showToast(message: "导出失败")
        }
    }

    private func shareViaSystem() {
        let fileURL = LogManager.shared.logFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            toastManager.showToast(message: "日志文件不存在")
            return
        }
        let picker = NSSharingServicePicker(items: [fileURL])
        guard let window = NSApp.keyWindow,
              let contentView = window.contentView else { return }
        picker.show(relativeTo: .zero, of: contentView, preferredEdge: .minY)
    }

    private var defaultExportFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "relay-\(formatter.string(from: Date())).log"
    }

}

// MARK: - Log Table Row

private struct LogTableRow: View {
    let line: String

    private var parsed: ParsedLogLine { ParsedLogLine(line: line) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(parsed.timestamp.map(String.init) ?? "")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 130, alignment: .leading)

            Group {
                if let level = parsed.level {
                    LogLevelBadge(level: level)
                } else {
                    EmptyView()
                }
            }
            .frame(width: 70, alignment: .leading)

            Text(parsed.category.map(String.init) ?? "")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 120, alignment: .leading)

            Text(String(parsed.message))
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(nil)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(parsed.level?.rowBackground ?? Color.clear)
    }
}

// MARK: - Level Badge

private struct LogLevelBadge: View {
    let level: LogLevel

    var body: some View {
        Text(level.rawValue)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(level.accentTint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(level.accentTint.opacity(0.12))
            )
    }
}

// MARK: - Parsed log line

/// Splits `[timestamp] [LEVEL] [Category] message` into its component parts.
private struct ParsedLogLine {
    let level: LogLevel?
    let timestamp: Substring?
    let category: Substring?
    let message: Substring

    init(line: String) {
        var remaining = Substring(line)
        let timestamp = Self.consumeBracket(&remaining)
        let levelRaw = Self.consumeBracket(&remaining)
        let category = Self.consumeBracket(&remaining)
        let level = levelRaw.flatMap { LogLevel(rawValue: String($0)) }

        self.timestamp = (level != nil) ? timestamp : nil
        self.level = level
        self.category = (level != nil) ? category : nil
        self.message = (level != nil) ? remaining : Substring(line)
    }

    private static func consumeBracket(_ s: inout Substring) -> Substring? {
        let trimmed = s.drop(while: { $0 == " " })
        guard trimmed.first == "[",
              let close = trimmed.firstIndex(of: "]") else { return nil }
        let inner = trimmed[trimmed.index(after: trimmed.startIndex)..<close]
        s = trimmed[trimmed.index(after: close)...].drop(while: { $0 == " " })
        return inner
    }
}

// MARK: - Filter Chip

private struct FilterChip: View {
    enum FillStyle {
        case accent
        case tint(Color)
        case glass
    }

    let title: String
    let textColor: Color
    let fillStyle: FillStyle
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(textColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(background)
                .overlay(overlay)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var background: some View {
        switch fillStyle {
        case .accent:
            Capsule(style: .continuous).fill(Color.accentColor)
        case .tint(let color):
            Capsule(style: .continuous).fill(color)
        case .glass:
            Capsule(style: .continuous).fill(.thinMaterial)
        }
    }

    @ViewBuilder
    private var overlay: some View {
        if case .glass = fillStyle {
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        }
    }
}

// MARK: - Level colors

private extension LogLevel {
    /// Tint color used for badges and filter chip selected state.
    /// Matches Pencil design: DEBUG=blue(accent), INFO=green(success), WARN=orange, ERROR=red(danger).
    var accentTint: Color {
        switch self {
        case .debug:   return .blue
        case .info:    return .green
        case .warning: return .orange
        case .error:   return .red
        }
    }

    /// Text color for the filter chip in its unselected state.
    /// Pencil: Info/Debug use neutral greys, Warning/Error keep their tint.
    var chipTextColor: Color {
        switch self {
        case .debug:   return Color.secondary.opacity(0.7)
        case .info:    return .secondary
        case .warning: return .orange
        case .error:   return .red
        }
    }

    var displayTitle: String {
        switch self {
        case .debug:   return "Debug"
        case .info:    return "Info"
        case .warning: return "Warning"
        case .error:   return "Error"
        }
    }

    var rowBackground: Color {
        switch self {
        case .warning: return Color.orange.opacity(0.06)
        case .error:   return Color.red.opacity(0.06)
        default:       return Color.clear
        }
    }
}
