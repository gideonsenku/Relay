//
//  AppDetailComponents.swift
//  RelayMac
//
//  Pieces every tab of the app page shares: the grouped form centred in a
//  reading-width column, the icon / name / description header above the first
//  section, the soft accent badge ("已修改", "当前") and display formatting.
//

import SwiftUI

/// One tab of the app page: a grouped form whose sections stay in a centred
/// column (the design's 640 pt) however wide the window is. The margins go on
/// the scroll content, so the scroller stays at the window edge.
struct AppDetailForm<Content: View>: View {
    @ViewBuilder var content: Content

    @State private var width: CGFloat = 0

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .contentMargins(.horizontal, sideMargin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var sideMargin: CGFloat {
        max(0, (width - Self.columnWidth) / 2)
    }

    /// The design's 640 pt column plus the form's own section insets.
    static var columnWidth: CGFloat { 680 }
}

/// The first section's header: the app header, then the section title.
struct AppSectionHeader: View {
    var app: AppModel?
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let app {
                AppPageHeader(app: app)
            }
            Text(title)
        }
    }
}

/// 64 pt icon, name and the app's own description, as at the top of the design.
struct AppPageHeader: View {
    let app: AppModel

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Short text sits centred on the icon; a long description grows below it.
        HStack(alignment: .top, spacing: 16) {
            AppIconView(app: app, size: 64, isDark: IconDarkness.isDark(colorScheme: colorScheme))
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                if app.hasDescription {
                    CollapsibleDescription(app: app)
                }
            }
            .frame(minHeight: 64)
            Spacer(minLength: 0)
        }
        .textCase(nil)
        .padding(.top, 4)
    }
}

/// The description under the name, cut to a few lines with 展开全部 when it runs long
/// (some subscriptions put whole manuals in `desc_html`).
private struct CollapsibleDescription: View {
    let app: AppModel

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0

    private static let collapsedHeight: CGFloat = 76

    var body: some View {
        let long = fullHeight > Self.collapsedHeight + 8
        VStack(alignment: .leading, spacing: 4) {
            AppDescriptionText(app: app)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                .frame(maxHeight: long && !expanded ? Self.collapsedHeight : nil, alignment: .top)
                .clipped()
                .mask {
                    if long && !expanded {
                        LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    } else {
                        Rectangle()
                    }
                }
            if long {
                Button(expanded ? "收起" : "展开全部") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .font(.body.weight(.regular))
                    .foregroundStyle(.accentText)
            }
        }
    }
}

/// `desc` / `descs` as text, `desc_html` / `descs_html` rendered as HTML.
struct AppDescriptionText: View {
    let app: AppModel

    @Environment(\.accentPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let desc = app.desc, !desc.isEmpty {
                Text(desc)
            }
            ForEach(app.descs ?? [], id: \.self) { line in
                Text(line)
            }
            if let html = htmlSource, let attributed = Self.attributed(html) {
                Text(attributed)
            }
        }
        .font(.body.weight(.regular))
        .lineSpacing(3)
        .foregroundStyle(.secondary)
        .tint(palette.text)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var htmlSource: String? {
        let parts = [app.desc_html].compactMap { $0 } + (app.descs_html ?? [])
        let joined = parts.filter { !$0.isEmpty }.joined(separator: "<br>")
        return joined.isEmpty ? nil : joined
    }

    /// Drops the HTML-defaulted black foreground so the text follows the appearance.
    private static func attributed(_ html: String) -> AttributedString? {
        guard let data = html.data(using: .utf8),
              let ns = try? NSAttributedString(data: data, options: [
                  .documentType: NSAttributedString.DocumentType.html,
                  .characterEncoding: String.Encoding.utf8.rawValue
              ], documentAttributes: nil) else { return nil }
        let mutable = NSMutableAttributedString(attributedString: ns)
        let range = NSRange(location: 0, length: mutable.length)
        mutable.removeAttribute(.foregroundColor, range: range)
        mutable.removeAttribute(.font, range: range)
        // HTML margins become paragraph spacing and blank lines; keep plain line breaks.
        mutable.removeAttribute(.paragraphStyle, range: range)
        if let blanks = try? NSRegularExpression(pattern: "\\s*\\n\\s*") {
            for match in blanks.matches(in: mutable.string, range: NSRange(location: 0, length: mutable.length)).reversed() {
                mutable.replaceCharacters(in: match.range, with: "\n")
            }
        }
        let text = mutable.string as NSString
        var start = 0, end = text.length
        while start < end, CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: start)) ?? " ") { start += 1 }
        while end > start, CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: end - 1)) ?? " ") { end -= 1 }
        let trimmed = mutable.attributedSubstring(from: NSRange(location: start, length: end - start))
        return try? AttributedString(trimmed, including: \.swiftUI)
    }
}

/// Soft accent chip from the palette: "已修改" next to an edited setting, "当前" on a session.
struct AppDetailBadge: View {
    let text: String
    var large = false

    @Environment(\.accentPalette) private var palette

    var body: some View {
        Text(text)
            .font(.system(size: large ? 12 : 11, weight: .semibold))
            .padding(.horizontal, large ? 8 : 6)
            .padding(.vertical, large ? 2 : 1)
            .background(palette.soft, in: RoundedRectangle(cornerRadius: large ? 6 : 5, style: .continuous))
            .foregroundStyle(palette.softText)
            .fixedSize()
    }
}

// MARK: - Formatting

enum AppDetailFormat {
    /// BoxJS stores session times as ISO 8601, with or without fractions.
    static func date(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }

    /// "今天 07:00", "昨天 21:14", "11月27日 07:00" (with the year when it isn't this year).
    static func time(_ date: Date) -> String {
        let calendar = Calendar.current
        let clock = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(.relay))
        if calendar.isDateInToday(date) { return "今天 \(clock)" }
        if calendar.isDateInYesterday(date) { return "昨天 \(clock)" }
        return date.relayDateTime
    }

    /// "11月20日", "2024年3月2日".
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        let style = sameYear
            ? Date.FormatStyle().month(.defaultDigits).day()
            : Date.FormatStyle().year().month(.defaultDigits).day()
        return date.formatted(style.locale(.relay))
    }

    static func day(_ raw: String) -> String {
        date(raw).map(day) ?? raw
    }

    /// "860 B", "1.2 KB", "3.4 MB".
    static func bytes(_ count: Int) -> String {
        if count < 1024 { return "\(count) B" }
        if count < 1024 * 1024 { return String(format: "%.1f KB", Double(count) / 1024) }
        return String(format: "%.1f MB", Double(count) / 1024 / 1024)
    }

    /// A stored value in one short line: short values as written, long ones by size.
    static func valueSummary(_ value: JSONValue, previewLong: Bool) -> String {
        if value.isEmptyValue { return "未设置" }
        let text = value.displayText
        let short = text.count <= 32 && !text.contains(where: \.isNewline)
        if short {
            if case .string = value { return "\"\(text)\"" }
            return text
        }
        let size = bytes(text.utf8.count)
        guard previewLong else { return size }
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "\(size) · \(flat.prefix(80))"
    }

    /// File name of a script URL ("jd.js"), or the raw value when it has none.
    static func scriptFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: trimmed), !url.lastPathComponent.isEmpty, url.lastPathComponent != "/" {
            return url.lastPathComponent
        }
        return trimmed
    }
}

// MARK: - Actions

@MainActor
enum AppDetailActions {
    /// Applies the session's data and marks it current, as the web UI's "使用" does.
    static func use(_ session: Session, boxModel: BoxJsViewModel, toast: ToastManager) {
        boxModel.useAppSession(sessionId: session.id, appId: session.appId)
        boxModel.linkAppSession(sessionId: session.id, appId: session.appId)
        toast.showToast(message: "已切换到「\(session.name)」")
    }

    /// The script is running, or (for the app's primary script) waiting its turn in a batch.
    static func isRunning(_ script: RunScript, app: AppModel, runs: RunHistory) -> Bool {
        let url = RunHistory.resolvedScriptURL(script.script)
        if runs.isRunning(scriptURL: url, appId: app.id) { return true }
        guard runs.queuedAppIDs.contains(app.id), let primary = RunHistory.primaryScript(of: app) else { return false }
        return RunHistory.resolvedScriptURL(primary.script) == url
    }

    /// Runs one script of the app (not necessarily its primary one) and reports the result.
    static func run(_ script: RunScript, app: AppModel) {
        guard !isRunning(script, app: app, runs: RunHistory.shared) else { return }
        Task { @MainActor in
            let record = await RunHistory.shared.run(script, app: app)
            AppServices.shared.toast.showToast(message: record.failed
                ? "\(script.name) 运行失败"
                : "\(script.name) 运行完成")
            AppServices.shared.boxModel.fetchData()
        }
    }

    /// The app's scripts: its own `script` first, then the listed ones.
    static func scripts(of app: AppModel) -> [RunScript] {
        var list: [RunScript] = []
        if let script = app.script, !script.isEmpty {
            list.append(RunScript(name: "运行脚本", script: script, timeout: app.scriptTimeout))
        }
        list.append(contentsOf: app.scripts ?? [])
        return list
    }
}
