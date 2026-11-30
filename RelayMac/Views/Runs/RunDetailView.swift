//
//  RunDetailView.swift
//  RelayMac
//
//  One run (design board "运行详情"): the app and result in the toolbar, a
//  summary box (what failed, then the facts and the app's recent runs) and the
//  run log with the system find bar. ⌘↩ reruns through the 应用 menu, since
//  the page publishes the run's app as `appCommands`. ⌘J shows the AI 助手
//  beside the log (`AssistantRunPanel`), asking about this run.
//

import AppKit
import SwiftUI

struct RunDetailView: View {
    let recordID: UUID

    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @EnvironmentObject var catalog: AppCatalog
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared
    @ObservedObject private var assistantPage = AppServices.shared.assistantPage
    @Environment(\.colorScheme) private var colorScheme
    @State private var finder = LogFinder()

    var body: some View {
        if let record = runs.record(id: recordID) {
            let output = RunOutput(record)
            let app = record.appId.flatMap { catalog.appsByID[$0] }
            content(record, output: output)
                .navigationTitle(Self.title(of: record))
                .toolbar(removing: .title)
                .toolbar { toolbar(record, output: output, app: app) }
                .focusedSceneValue(\.appCommands, rerunsThroughApp(record, app: app).map { app in
                    AppCommandContext(apps: [app], open: { nav.open(.app(id: app.id)) }, quickLook: nil)
                })
                .inspector(isPresented: $assistantPage.runPanelShown) {
                    AssistantRunPanel(record: record, output: output, app: app)
                        .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
                }
                .focusedSceneValue(\.assistantPanel, AssistantPanelContext(
                    isShown: assistantPage.runPanelShown,
                    toggle: { [assistantPage] in assistantPage.runPanelShown.toggle() }
                ))
        } else {
            ContentUnavailableView("这条记录已被清除", systemImage: "waveform.path.ecg")
                .navigationTitle("运行记录")
        }
    }

    private func content(_ record: RunRecord, output: RunOutput) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            RunSummaryBox(record: record, output: output, history: runs.recentRuns(endingWith: record), open: open)
            logBox(output)
            if let newer = runs.newerRun(than: record) {
                newerRun(newer)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func logBox(_ output: RunOutput) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("运行日志")
                    .font(.body.weight(.semibold))
                Text(output.isEmpty ? "没有输出" : "\(output.lineCount) 行")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                let errors = output.count(.error)
                let warnings = output.count(.warning)
                if errors > 0 {
                    StatusLabel("\(errors) 个错误", systemImage: "xmark.circle", color: RunColors.errorText)
                }
                if warnings > 0 {
                    StatusLabel("\(warnings) 个警告", systemImage: "exclamationmark.triangle", color: RunColors.warningText)
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .frame(height: 40)

            Divider()

            LogTextView(output: output, finder: finder)
        }
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// A later run of the same app, e.g. after 重新运行.
    private func newerRun(_ newer: RunRecord) -> some View {
        HStack(spacing: 6) {
            if newer.isRunning {
                ProgressView().controlSize(.small)
                Text("正在重新运行…")
            } else {
                Image(systemName: newer.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(newer.failed ? Color.red : Color.green)
                Text(newer.failed
                     ? "\(newer.relativeTime) 又运行了一次：失败"
                     : "\(newer.relativeTime) 又运行了一次：成功，用时 \(newer.durationText)")
                Button("查看") { open(newer) }
                    .buttonStyle(.link)
                    .foregroundStyle(.accentText)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    // MARK: Toolbar

    static func title(of record: RunRecord) -> String {
        record.scriptName == record.appName ? record.appName : "\(record.appName) · \(record.scriptName)"
    }

    @ToolbarContentBuilder
    private func toolbar(_ record: RunRecord, output: RunOutput, app: AppModel?) -> some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HStack(spacing: 10) {
                if let app {
                    AppIconView(app: app, size: 28, isDark: IconDarkness.isDark(colorScheme: colorScheme))
                } else {
                    AppIconView(iconURL: nil, title: record.appName, seed: record.seriesKey, size: 28)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.title(of: record))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    RunResultLine(record: record)
                        .font(.system(size: 11.5))
                }
            }
            .accessibilityElement(children: .combine)
        }
        .sharedBackgroundVisibility(.hidden)

        // The title item replaces the window title, so nothing else pushes the actions to the trailing edge.
        ToolbarSpacer(.flexible, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                finder.showFindBar()
            } label: {
                Label("查找", systemImage: "magnifyingglass")
            }
            .help("在运行日志中查找")
            .disabled(output.isEmpty)

            Button {
                PlatformBridge.copyToPasteboard(output.text)
                toastManager.showToast(message: "已拷贝 \(output.lineCount) 行日志")
            } label: {
                Label("拷贝日志", systemImage: "doc.on.doc")
            }
            .help("拷贝运行日志")
            .disabled(output.isEmpty)

            Toggle(isOn: $assistantPage.runPanelShown) {
                Label("AI 助手", systemImage: "sparkles")
            }
            .help(assistantPage.runPanelShown ? "隐藏 AI 助手 (⌘J)" : "问 AI 助手这次运行 (⌘J)")

            if let app {
                Button {
                    nav.open(.app(id: app.id))
                } label: {
                    Label("打开应用", systemImage: "arrow.up.forward.app")
                }
                .help("打开「\(app.name)」")
            }
        }

        ToolbarItem(placement: .primaryAction) {
            let running = runs.records.contains { $0.seriesKey == record.seriesKey && $0.isRunning }
                || record.appId.map(runs.queuedAppIDs.contains) == true
            Button {
                guard !running else { return }
                rerun(record, app: app)
            } label: {
                RunButtonLabel(title: "重新运行", systemImage: "arrow.clockwise", isRunning: running, onAccentFill: true)
                    .labelStyle(.titleAndIcon)
            }
            .prominentAccentButton()
            .help(running ? "正在运行「\(record.scriptName)」…"
                  : rerunsThroughApp(record, app: app) != nil ? "重新运行 (⌘↩)" : "重新运行这个脚本")
        }
    }

    // MARK: Actions

    /// The app when this run was its primary script, so 应用 › 运行脚本 (⌘↩) reruns the same thing.
    private func rerunsThroughApp(_ record: RunRecord, app: AppModel?) -> AppModel? {
        guard let app, let primary = RunHistory.primaryScript(of: app),
              RunHistory.resolvedScriptURL(primary.script) == record.scriptURL else { return nil }
        return app
    }

    private func rerun(_ record: RunRecord, app: AppModel?) {
        if let app = rerunsThroughApp(record, app: app) {
            AppServices.shared.run([app])
            return
        }
        let timeout = app?.scripts?.first { RunHistory.resolvedScriptURL($0.script) == record.scriptURL }?.timeout
        let script = RunScript(name: record.scriptName, script: record.scriptURL, timeout: timeout)
        Task { @MainActor in
            let result = await RunHistory.shared.run(script, app: app)
            toastManager.showToast(message: result.failed
                                   ? "\(record.scriptName) 运行失败：\(result.failureSummary ?? "")"
                                   : "\(record.scriptName) 运行完成")
        }
    }

    /// Shows another run in place of this one, so ⌘[ still goes back to the list.
    private func open(_ other: RunRecord) {
        guard other.id != recordID else { return }
        if let last = nav.path.indices.last, nav.path[last] == .run(id: recordID) {
            nav.path[last] = .run(id: other.id)
        } else {
            nav.open(.run(id: other.id))
        }
    }
}

// MARK: - Summary

/// "今天 07:05 · 失败" with its status icon.
struct RunResultLine: View {
    let record: RunRecord

    var body: some View {
        if record.isRunning {
            Text("\(record.relativeTime) · 运行中…")
                .foregroundStyle(.secondary)
        } else if record.failed {
            Label {
                Text("\(record.relativeTime) · 失败")
            } icon: {
                Image(systemName: "xmark.circle.fill")
            }
            .labelStyle(TightLabelStyle())
            .foregroundStyle(RunColors.errorText)
        } else {
            Label {
                Text("\(record.relativeTime) · 成功")
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            .labelStyle(TightLabelStyle())
        }
    }
}

/// The 运行详情 box: what happened on the left, the facts on the right
/// (stacked when the window is narrow).
private struct RunSummaryBox: View {
    let record: RunRecord
    let output: RunOutput
    let history: [RunRecord]
    let open: (RunRecord) -> Void

    @State private var width: CGFloat = 800

    private var sideBySide: Bool { width - 32 >= 600 }

    var body: some View {
        let layout = sideBySide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        layout {
            RunStatusCallout(record: record, output: output)
                .frame(width: sideBySide ? max(240, (width - 52) * 0.38) : nil)
                .frame(maxHeight: sideBySide ? .infinity : nil, alignment: .top)
            RunFactsGrid(record: record, history: history, open: open)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct RunStatusCallout: View {
    let record: RunRecord
    let output: RunOutput

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(record.failed ? RunColors.errorText : Color.primary)
                if let detail {
                    Text(detail)
                        .font(record.failed ? .callout.monospaced() : .callout)
                        .foregroundStyle(record.failed ? Color.primary : Color.secondary)
                        .lineLimit(5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if record.isRunning {
            ProgressView().controlSize(.small).frame(width: 22, height: 22)
        } else {
            Image(systemName: record.failed ? "exclamationmark.octagon.fill" : "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(record.failed ? Color.red : Color.green)
                .frame(width: 22, height: 22)
        }
    }

    private var requestFailure: String? {
        guard let exception = record.exception, exception.hasPrefix("请求失败：") else { return nil }
        return String(exception.dropFirst("请求失败：".count))
    }

    private var title: String {
        if record.isRunning { return "正在运行…" }
        if record.failed { return requestFailure != nil ? "没能请求 BoxJS" : "运行失败" }
        return "运行成功"
    }

    private var detail: String? {
        if record.isRunning { return "脚本返回后，这里会显示结果和日志。" }
        if record.failed {
            return requestFailure ?? record.exception?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "脚本抛出了异常"
        }
        return output.notification ?? "脚本没有报错。"
    }

    private var fill: Color {
        if record.isRunning { return Color.primary.opacity(0.05) }
        return record.failed ? RunColors.errorFill : RunColors.successFill
    }
}

private struct RunFactsGrid: View {
    let record: RunRecord
    let history: [RunRecord]
    let open: (RunRecord) -> Void

    private let columns = 4

    private enum Value {
        case text(String)
        case script
        case history
    }

    private struct Fact: Identifiable {
        let label: String
        let value: Value
        var span = 1
        var id: String { label }
    }

    private var facts: [Fact] {
        var facts = [
            Fact(label: "开始", value: .text(record.startText)),
            Fact(label: "用时", value: .text(record.durationText)),
            Fact(label: "触发", value: .text(record.trigger.label))
        ]
        if let session = record.session { facts.append(Fact(label: "会话", value: .text(session))) }
        if let env = record.env { facts.append(Fact(label: "环境", value: .text(env))) }
        facts.append(Fact(label: "脚本", value: .script))
        if history.count > 1 { facts.append(Fact(label: "最近 \(history.count) 次", value: .history, span: 2)) }
        return facts
    }

    private var rows: [[Fact]] {
        var rows: [[Fact]] = []
        var row: [Fact] = []
        var used = 0
        for fact in facts {
            if used + fact.span > columns {
                rows.append(row)
                row = []
                used = 0
            }
            row.append(fact)
            used += fact.span
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 14) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(rows[index]) { fact in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(fact.label)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            value(fact.value)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .gridCellColumns(fact.span)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func value(_ value: Value) -> some View {
        switch value {
        case .text(let text):
            Text(text)
                .monospacedDigit()
                .lineLimit(1)
                .textSelection(.enabled)
        case .script:
            Group {
                if let url = URL(string: record.scriptURL), ["http", "https"].contains(url.scheme ?? "") {
                    Link(record.scriptFileName, destination: url)
                } else {
                    Text(record.scriptFileName)
                }
            }
            .font(.callout.monospaced())
            .foregroundStyle(.accentText)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(record.scriptURL)
            .contextMenu {
                Button("拷贝脚本地址") { PlatformBridge.copyToPasteboard(record.scriptURL) }
            }
        case .history:
            HStack(spacing: 3) {
                ForEach(history) { run in
                    Button {
                        open(run)
                    } label: {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(run.failed ? Color.red : Color.green)
                            .frame(width: 14, height: 14)
                            .overlay {
                                Image(systemName: run.failed ? "xmark" : "checkmark")
                                    .font(.system(size: 7.5, weight: .heavy))
                                    .foregroundStyle(.white)
                            }
                    }
                    .buttonStyle(.plain)
                    .help("\(run.relativeTime) · \(run.failed ? "失败" : "成功") · \(run.durationText)")
                }
                let failures = history.filter(\.failed).count
                Text(failures == 0 ? "全部成功" : "\(failures) 次失败")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 5)
            }
            .padding(.top, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("最近 \(history.count) 次：成功 \(history.count - history.filter(\.failed).count) 次，失败 \(history.filter(\.failed).count) 次")
        }
    }
}

// MARK: - Small pieces

/// Icon and title 4 pt apart, for compact status lines.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// A status count with its icon, in one colour ("1 个错误").
struct StatusLabel: View {
    let title: String
    let systemImage: String
    let color: Color

    init(_ title: String, systemImage: String, color: Color) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .labelStyle(TightLabelStyle())
            .foregroundStyle(color)
    }
}
