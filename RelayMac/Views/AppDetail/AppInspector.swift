//
//  AppInspector.swift
//  RelayMac
//
//  The app page's trailing inspector (⌥⌘I): properties, the app's scripts with
//  a run button each, its data keys, and recent activity (Relay's runs and
//  saved sessions). Plain rows on the inspector's own background, no boxes.
//

import SwiftUI

struct AppInspector: View {
    let app: AppModel
    let scripts: [RunScript]
    let openTab: (AppDetailTab) -> Void

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var catalog: AppCatalog
    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @Environment(\.accentPalette) private var palette
    @ObservedObject private var runs = RunHistory.shared

    private static let keyLimit = 6
    private static let activityLimit = 5

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                properties
                if !scripts.isEmpty { scriptsSection }
                if !keys.isEmpty { keysSection }
                activitySection
            }
            .font(.body)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 属性

    private var properties: some View {
        InspectorSection("属性") {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
                propertyRow("上次运行") { lastRun }
                propertyRow("当前会话") { sessionPicker }
                if let group {
                    propertyRow("订阅") {
                        HStack(spacing: 6) {
                            AppIconView(iconURL: group.iconURL, title: group.name, seed: group.id, size: 18)
                            Text(group.name).lineLimit(1)
                        }
                    }
                }
                if !app.author.isEmpty {
                    propertyRow("作者") {
                        Text(app.author.hasPrefix("@") ? String(app.author.dropFirst()) : app.author)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
                if let repo = repoURL {
                    propertyRow("仓库") {
                        Link(repoLabel(repo), destination: repo)
                            .foregroundStyle(.accentText)
                            .help(repo.absoluteString)
                    }
                }
            }
        }
    }

    private func propertyRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            value()
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        }
    }

    @ViewBuilder
    private var lastRun: some View {
        if let record = runs.last(appId: app.id) {
            Button {
                nav.open(.run(id: record.id))
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor(record))
                        .frame(width: 7, height: 7)
                    Text(record.isRunning ? "运行中…" : "\(record.resultText) · \(AppDetailFormat.time(record.startedAt))")
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(record.failureSummary ?? "查看这次运行")
        } else {
            Text("—")
                .foregroundStyle(.tertiary)
                .help("Relay 只记录在这里运行的脚本")
        }
    }

    @ViewBuilder
    private var sessionPicker: some View {
        if sessions.isEmpty {
            Text("无会话").foregroundStyle(.tertiary)
        } else {
            Picker(selection: sessionSelection) {
                if !sessions.contains(where: { $0.id == currentSessionID }) {
                    Text("未选择").tag("")
                }
                ForEach(sessions) { session in
                    Label(session.name, systemImage: "person").tag(session.id)
                }
            } label: {
                Text("当前会话")
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
            .help("切换会话会把它的数据写回应用")
        }
    }

    private var sessionSelection: Binding<String> {
        Binding {
            sessions.contains(where: { $0.id == currentSessionID }) ? (currentSessionID ?? "") : ""
        } set: { id in
            guard id != currentSessionID, let session = sessions.first(where: { $0.id == id }) else { return }
            AppDetailActions.use(session, boxModel: boxModel, toast: toastManager)
        }
    }

    // MARK: 脚本

    private var scriptsSection: some View {
        InspectorSection("脚本") {
            ForEach(Array(scripts.enumerated()), id: \.offset) { _, script in
                let url = RunHistory.resolvedScriptURL(script.script)
                let file = AppDetailFormat.scriptFileName(url)
                let running = AppDetailActions.isRunning(script, app: app, runs: runs)
                HStack(spacing: 8) {
                    Text(file)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Text(script.name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        guard !running else { return }
                        AppDetailActions.run(script, app: app)
                    } label: {
                        Group {
                            if running {
                                RunSpinner(size: .mini)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9))
                            }
                        }
                        .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .help(running ? "正在运行 \(file)…" : "运行 \(file)")
                    .accessibilityLabel(running ? "正在运行 \(file)" : "运行 \(file)")
                }
                .frame(minHeight: 32)
                .help(url)
            }
        }
    }

    // MARK: 数据键

    private var keysSection: some View {
        InspectorSection("数据键") {
            ForEach(keys.prefix(Self.keyLimit), id: \.self) { key in
                HStack(spacing: 8) {
                    Text(key)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(AppDetailFormat.valueSummary(value(of: key), previewLong: false))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .frame(minHeight: 26)
            }
            if keys.count > Self.keyLimit {
                Button("全部 \(keys.count) 个键") { openTab(.data) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.accentText)
                    .frame(minHeight: 26)
            }
        }
    }

    private func value(of key: String) -> JSONValue {
        boxModel.boxData.datas[key] ?? .null
    }

    // MARK: 动态

    private var activitySection: some View {
        InspectorSection("动态", spacing: 10) {
            if activity.isEmpty {
                Text("还没有动态。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activity) { item in
                    Group {
                        if let runID = item.runID {
                            Button { nav.open(.run(id: runID)) } label: { activityRow(item) }
                                .buttonStyle(.plain)
                        } else {
                            activityRow(item)
                        }
                    }
                }
            }
        }
    }

    private func activityRow(_ item: ActivityItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(item.color)
                .frame(width: 7, height: 7)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                Text(item.subtitle).foregroundStyle(.secondary)
            }
            .font(.system(size: 12.5))
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private struct ActivityItem: Identifiable {
        let id: String
        let date: Date
        let title: String
        let subtitle: String
        let color: Color
        var runID: UUID?
    }

    /// Relay's runs of this app and its saved sessions, newest first. Changes made
    /// elsewhere (the web UI, scripts) leave no trace BoxJS reports, so they aren't here.
    private var activity: [ActivityItem] {
        var items: [ActivityItem] = runs.records(appId: app.id).prefix(Self.activityLimit).map { record in
            let title: String
            switch record.succeeded {
            case nil: title = "正在运行"
            case true?: title = "运行成功 · \(record.durationText)"
            case false?: title = "运行失败 · \(record.durationText)"
            }
            return ActivityItem(
                id: record.id.uuidString,
                date: record.startedAt,
                title: title,
                subtitle: "\(AppDetailFormat.time(record.startedAt)) · \(record.trigger.label)",
                color: dotColor(record),
                runID: record.id
            )
        }
        for session in sessions {
            guard let date = AppDetailFormat.date(session.createTime) else { continue }
            items.append(ActivityItem(
                id: "session-\(session.id)",
                date: date,
                title: "保存会话「\(session.name)」",
                subtitle: AppDetailFormat.day(date),
                color: Color(nsColor: .tertiaryLabelColor)
            ))
        }
        // Settings the AI 助手 changed (its saved conversations).
        for change in AssistantAppChange.changes(to: app, in: AppServices.shared.assistant.history) {
            items.append(ActivityItem(id: change.id, date: change.date, title: change.title,
                                      subtitle: "\(AppDetailFormat.day(change.date)) · AI 助手对话", color: palette.fill))
        }
        return Array(items.sorted { $0.date > $1.date }.prefix(Self.activityLimit))
    }

    private func dotColor(_ record: RunRecord) -> Color {
        switch record.succeeded {
        case nil: return palette.fill
        case true?: return .green
        case false?: return .red
        }
    }

    // MARK: Data

    private var sessions: [Session] {
        boxModel.boxData.sessions.filter { $0.appId == app.id }
    }

    private var currentSessionID: String? {
        boxModel.boxData.curSessions?[app.id]
    }

    private var keys: [String] { app.keys ?? [] }

    private var group: AppGroup? {
        catalog.groups.first { $0.apps.contains { $0.id == app.id } }
    }

    private var repoURL: URL? {
        guard let repo = app.repo?.trimmingCharacters(in: .whitespaces), let url = URL(string: repo),
              url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    private func repoLabel(_ url: URL) -> String {
        guard let host = url.host?.lowercased() else { return url.absoluteString }
        if host.hasSuffix("github.com") { return "GitHub" }
        if host.hasSuffix("gitlab.com") { return "GitLab" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Small secondary heading over a group of plain inspector rows.
private struct InspectorSection<Content: View>: View {
    let title: String
    var spacing: CGFloat = 2
    @ViewBuilder var content: Content

    init(_ title: String, spacing: CGFloat = 2, @ViewBuilder content: () -> Content) {
        self.title = title
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, spacing < 4 ? 4 : 0)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
