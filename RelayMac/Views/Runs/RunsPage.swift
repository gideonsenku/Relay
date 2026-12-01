//
//  RunsPage.swift
//  RelayMac
//
//  运行记录 (方向 D): every script Relay ran, by day, on the left; the chosen
//  run on the right — what failed in a callout, the log with only-problems
//  and find, 重新运行 — and the AI 助手 beside it on ⌘J. ↑↓ or J/K move, ⌘'
//  jumps to the next failure.
//

import AppKit
import SwiftUI

struct RunsPage: View {
    @EnvironmentObject var catalog: AppCatalog
    @Environment(MacNavigator.self) var nav
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared
    @ObservedObject private var assistantPage = AppServices.shared.assistantPage
    @Environment(\.colorScheme) private var colorScheme

    enum Filter: String, CaseIterable, Identifiable {
        case all, failed
        var id: String { rawValue }
        var title: String { self == .all ? "全部" : "失败" }
    }

    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var confirmClear = false
    @State private var width: CGFloat = 1000
    @FocusState private var listFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            listColumn
                .frame(width: listWidth)
                .overlay(alignment: .trailing) { RColor.line2.frame(width: 1) }
            if let record = selected {
                RunDetailPane(record: record, showsAI: assistantPage.runPanelShown)
                    .id(record.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                REmptyState(systemImage: "waveform.path.ecg",
                            title: runs.records.isEmpty ? "还没有运行记录" : "选一条运行记录",
                            message: runs.records.isEmpty
                                ? "在 Relay 里运行的脚本会记在这里：日志、用时和报错。代理工具按计划自动运行的脚本不经过 Relay。"
                                : "左边选一条，看它的日志和结果。")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .rootFocusedSceneValue(\.runsCommands, RunsCommandContext(nextFailure: selectNextFailure))
        .onAppear {
            if selected == nil, let first = records.first { nav.selectedRun = first.id }
            listFocused = true
        }
        .confirmationDialog("清空全部运行记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                runs.clear()
                nav.selectedRun = nil
            }
        } message: {
            Text("只删除 Relay 保存的记录，不影响 BoxJS 里的数据。")
        }
    }

    /// Narrower while the AI panel shares the page, so the run itself keeps room.
    private var listWidth: CGFloat {
        assistantPage.runPanelShown ? min(300, max(240, width * 0.22)) : min(380, max(290, width * 0.3))
    }

    private var selected: RunRecord? {
        nav.selectedRun.flatMap { runs.record(id: $0) }
    }

    // MARK: List

    private var filterChips: some View {
        HStack(spacing: 2) {
            ForEach(Filter.allCases) { item in
                RChip(title: item.title, count: count(item), isOn: filter == item) { filter = item }
                    .fixedSize()
            }
        }
    }

    private var listColumn: some View {
        // Beside the AI panel the column is narrow: the filters move under the search field.
        let compactHeader = listWidth < 300
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("运行记录")
                    .font(RFont.pageTitle)
                    .foregroundStyle(RColor.text)
                    .fixedSize()
                Spacer(minLength: 4)
                if !compactHeader { filterChips }
                Menu {
                    Button("清空运行记录…", role: .destructive) { confirmClear = true }
                        .disabled(runs.records.isEmpty)
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(.rIcon)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .frame(height: 52)
            .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }

            RSearchField(prompt: "搜索应用或脚本", text: $query, width: nil, takesFind: false)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            if compactHeader {
                filterChips
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
            }

            if records.isEmpty {
                Text(runs.records.isEmpty ? "还没有运行记录" : (query.isEmpty ? "没有失败的运行" : "没有找到「\(query)」"))
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(days) { day in
                                RCaption(day.title)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 14)
                                    .padding(.bottom, 5)
                                ForEach(day.records) { record in
                                    RunListRow(record: record,
                                               app: record.appId.flatMap { catalog.appsByID[$0] },
                                               selected: record.id == nav.selectedRun,
                                               isDark: IconDarkness.isDark(colorScheme: colorScheme)) {
                                        nav.selectedRun = record.id
                                        listFocused = true
                                    }
                                    .id(record.id)
                                    .contextMenu { contextMenu(record) }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 20)
                    }
                    .onChange(of: nav.selectedRun) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                    }
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    moveSelection(by: press.key == .downArrow ? 1 : -1)
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "jkJK"), phases: [.down, .repeat]) { press in
                    guard press.modifiers.subtracting(.capsLock).isEmpty, KeyboardPreferences.singleKeyShortcutsEnabled else { return .ignored }
                    moveSelection(by: press.characters.lowercased() == "j" ? 1 : -1)
                    return .handled
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(_ record: RunRecord) -> some View {
        Button("重新运行") { RunActions.rerun(record, catalog: catalog) }
        if let appID = record.appId, catalog.appsByID[appID] != nil {
            Button("打开应用") { nav.open(.app(id: appID)) }
        }
        Divider()
        Button("拷贝日志") {
            PlatformBridge.copyToPasteboard(RunOutput(record).text)
            toastManager.showToast(message: "已拷贝日志")
        }
    }

    // MARK: Data

    private var records: [RunRecord] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return runs.records.filter { record in
            (filter == .all || record.failed)
                && (needle.isEmpty
                    || record.appName.lowercased().contains(needle)
                    || record.scriptName.lowercased().contains(needle)
                    || record.scriptFileName.lowercased().contains(needle)
                    || (record.appId ?? "").lowercased().contains(needle))
        }
    }

    private struct Day: Identifiable {
        let id: Date
        let records: [RunRecord]

        var title: String {
            let calendar = Calendar.current
            if calendar.isDateInToday(id) { return "今天" }
            if calendar.isDateInYesterday(id) { return "昨天" }
            return AppDetailFormat.day(id)
        }
    }

    /// Filtered records grouped by calendar day, newest first.
    private var days: [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        var current: (Date, [RunRecord])?
        for record in records {
            let day = calendar.startOfDay(for: record.startedAt)
            if current?.0 == day {
                current?.1.append(record)
            } else {
                if let current { days.append(Day(id: current.0, records: current.1)) }
                current = (day, [record])
            }
        }
        if let current { days.append(Day(id: current.0, records: current.1)) }
        return days
    }

    private func count(_ filter: Filter) -> Int {
        filter == .all ? runs.records.count : runs.records.filter(\.failed).count
    }

    // MARK: Actions

    private func selectNextFailure() {
        let list = records
        let start = list.firstIndex { $0.id == nav.selectedRun }.map { $0 + 1 } ?? 0
        let ordered = Array(list[min(start, list.count)...]) + Array(list[..<min(start, list.count)])
        if let next = ordered.first(where: \.failed) {
            nav.selectedRun = next.id
        }
    }

    private func moveSelection(by step: Int) {
        let list = records
        guard !list.isEmpty else { return }
        let current = list.firstIndex { $0.id == nav.selectedRun }
        let next = current.map { min(max($0 + step, 0), list.count - 1) } ?? (step > 0 ? 0 : list.count - 1)
        nav.selectedRun = list[next].id
    }
}

// MARK: - List row

private struct RunListRow: View {
    let record: RunRecord
    let app: AppModel?
    let selected: Bool
    let isDark: Bool
    let tap: () -> Void

    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            statusIcon
                .frame(width: 16)
            Group {
                if let app {
                    AppIconView(app: app, size: 22, isDark: isDark)
                } else {
                    AppIconView(iconURL: nil, title: record.appName, seed: record.seriesKey, size: 22)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(record.appName)
                    .font(RFont.bodyMedium)
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                Text(summary)
                    .font(RFont.caption)
                    .foregroundStyle(record.failed ? RColor.err : RColor.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(record.startedAt.relayClock)
                Text(record.isRunning ? "" : record.durationText)
            }
            .font(RFont.caption)
            .monospacedDigit()
            .foregroundStyle(RColor.text2)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .background(selected ? RSelectionTint.fill(palette, dark: colorScheme == .dark) : (hovering ? RColor.hover : .clear),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .onHover { hovering = $0 }
        .help(record.failureSummary ?? record.scriptURL)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "查看", tap)
    }

    @ViewBuilder
    private var statusIcon: some View {
        if record.isRunning {
            ProgressView().controlSize(.mini)
        } else {
            Image(systemName: record.failed ? "xmark.circle" : "checkmark.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(record.failed ? RColor.errDot : RColor.okDot)
                .accessibilityLabel(record.failed ? "失败" : "成功")
        }
    }

    private var summary: String {
        if record.isRunning { return "运行中…" }
        if let failure = record.failureSummary { return failure }
        let script = record.scriptName == record.appName ? record.scriptFileName : record.scriptName
        return "\(script) · \(record.trigger.label)"
    }
}

// MARK: - Detail

private struct RunDetailPane: View {
    let record: RunRecord
    let showsAI: Bool

    @EnvironmentObject var catalog: AppCatalog
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared
    @ObservedObject private var assistantPage = AppServices.shared.assistantPage
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accentPalette) private var palette
    @State private var finder = LogFinder()
    @State private var problemsOnly = false
    /// Beside the AI panel in a small window: 问 AI becomes an icon, the log header drops its line count.
    /// A flag, not the width, so resizing the window doesn't redraw the log every frame.
    @State private var narrow = false

    var body: some View {
        let output = RunOutput(record)
        let app = record.appId.flatMap { catalog.appsByID[$0] }
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header(app: app)
                    .padding(.top, 18)
                    .padding(.horizontal, 22)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        callout(output)
                        history
                        logCard(output)
                        if let newer = runs.newerRun(than: record) {
                            newerRun(newer)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: Bool.self) { $0.size.width < 560 } action: { narrow = $0 }
            // Takes its new width at once while the panel slides: an animated width
            // would lay the log out again on every frame.
            .transaction(value: showsAI) { $0.animation = nil }
            if showsAI {
                AssistantRunPanel(record: record, output: output, app: app)
                    .frame(width: 320)
                    .frame(maxHeight: .infinity)
                    .background(RColor.panel)
                    .overlay(alignment: .leading) { RColor.line2.frame(width: 1) }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: showsAI)
        .focusedSceneValue(\.appCommands, RunActions.app(for: record, app: app).map { app in
            AppCommandContext(apps: [app], open: { AppServices.shared.nav.open(.app(id: app.id)) })
        })
        .focusedSceneValue(\.assistantPanel, AssistantPanelContext(
            isShown: assistantPage.runPanelShown,
            toggle: { [assistantPage] in assistantPage.runPanelShown.toggle() }
        ))
    }

    // MARK: Header

    private func header(app: AppModel?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let app {
                    AppIconView(app: app, size: 40, isDark: IconDarkness.isDark(colorScheme: colorScheme))
                } else {
                    AppIconView(iconURL: nil, title: record.appName, seed: record.seriesKey, size: 40)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(record.appName)
                        .font(RFont.title)
                        .foregroundStyle(RColor.text)
                        .lineLimit(1)
                    badge
                        .fixedSize()
                }
                Text(meta)
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(meta)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button {
                    assistantPage.runPanelShown.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                        if !narrow {
                            Text("问 AI")
                            RKbd("⌘J")
                        }
                    }
                }
                .buttonStyle(RButtonStyle(kind: showsAI ? .ghost : .secondary))
                .background(showsAI ? RColor.chip : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .help(showsAI ? "隐藏 AI 助手 (⌘J)" : "问 AI 助手这次运行 (⌘J)")

                Button {
                    guard !isRerunning else { return }
                    RunActions.rerun(record, catalog: catalog)
                } label: {
                    RunButtonLabel(title: "重新运行", systemImage: "arrow.clockwise", isRunning: isRerunning,
                                   onAccentFill: true, spinnerSize: .mini)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.rPrimary)
                .help(isRerunning ? "正在运行「\(record.scriptName)」…" : "重新运行 (⌘↩)")

                Menu {
                    if let app {
                        Button("打开「\(app.name)」") { AppServices.shared.nav.open(.app(id: app.id)) }
                    }
                    Button("拷贝日志") {
                        let output = RunOutput(record)
                        PlatformBridge.copyToPasteboard(output.text)
                        toastManager.showToast(message: "已拷贝 \(output.lineCount) 行日志")
                    }
                    Button("拷贝脚本地址") { PlatformBridge.copyToPasteboard(record.scriptURL) }
                } label: {
                    Label("更多操作", systemImage: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(.rIcon)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .fixedSize()
        }
    }

    private var badge: some View {
        let (text, fill, ink): (String, Color, Color) = record.isRunning
            ? ("运行中", palette.fill.opacity(colorScheme == .dark ? 0.2 : 0.1), palette.text)
            : (record.failed ? ("失败", RColor.errSoft, RColor.err) : ("成功", RColor.okSoft, RColor.ok))
        return HStack(spacing: 5) {
            if record.isRunning { ProgressView().controlSize(.mini) }
            Text(text)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(ink)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(fill, in: Capsule())
    }

    /// "bilibili.js · 今天 07:05:00 · 用时 15.0 秒 · 手动 · 主账号 · Loon".
    private var meta: String {
        var parts = [record.scriptFileName, record.startText]
        if !record.isRunning { parts.append("用时 \(record.durationText)") }
        parts.append(record.trigger.label)
        if let session = record.session { parts.append(session) }
        if let env = record.env { parts.append(env) }
        return parts.joined(separator: " · ")
    }

    private var isRerunning: Bool {
        runs.records.contains { $0.seriesKey == record.seriesKey && $0.isRunning }
            || record.appId.map(runs.queuedAppIDs.contains) == true
    }

    // MARK: Body

    @ViewBuilder
    private func callout(_ output: RunOutput) -> some View {
        if record.failed {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 14, weight: .medium))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(requestFailure != nil ? "没能请求 BoxJS" : (record.failureSummary ?? "运行失败"))
                        .font(.system(size: 12.5, weight: .semibold))
                    if let detail = failureDetail {
                        Text(detail)
                            .font(.system(size: 11.5, design: .monospaced))
                            .opacity(0.85)
                            .lineLimit(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(RColor.err)
            .padding(12)
            .background(RColor.errSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else if !record.isRunning, let notification = output.notification {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(RColor.ok)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("脚本发出的通知")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(RColor.ok)
                    Text(notification)
                        .font(RFont.small)
                        .foregroundStyle(RColor.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RColor.okSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private var requestFailure: String? {
        guard let exception = record.exception, exception.hasPrefix("请求失败：") else { return nil }
        return String(exception.dropFirst("请求失败：".count))
    }

    private var failureDetail: String? {
        if let requestFailure { return requestFailure }
        let lines = (record.exception ?? "").split(whereSeparator: \.isNewline).dropFirst()
        let rest = lines.prefix(3).joined(separator: "\n")
        return rest.isEmpty ? nil : rest
    }

    /// The app's last few runs as dots, oldest first; each opens its run.
    @ViewBuilder
    private var history: some View {
        let recent = runs.recentRuns(endingWith: record, count: 12)
        if recent.count > 1 {
            HStack(spacing: 8) {
                Text("最近 \(recent.count) 次")
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                HStack(spacing: 5) {
                    ForEach(recent) { run in
                        Button {
                            AppServices.shared.nav.selectedRun = run.id
                        } label: {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(run.isRunning ? palette.fill : (run.failed ? RColor.errDot : RColor.okDot))
                                .frame(width: 8, height: 14)
                                .opacity(run.id == record.id ? 1 : 0.55)
                                .overlay {
                                    if run.id == record.id {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .strokeBorder(RColor.text.opacity(0.5), lineWidth: 1)
                                            .padding(-2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help("\(run.relativeTime) · \(run.resultText) · \(run.durationText)")
                    }
                }
            }
        }
    }

    private func logCard(_ output: RunOutput) -> some View {
        let shown = problemsOnly ? output.problemsOnly : output
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("运行日志")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(RColor.text)
                    .fixedSize()
                if !narrow || output.isEmpty {
                    Text(output.isEmpty ? "没有输出" : "\(output.lineCount) 行")
                        .font(RFont.caption)
                        .foregroundStyle(RColor.text2)
                        .monospacedDigit()
                        .fixedSize()
                }
                let errors = output.count(.error)
                let warnings = output.count(.warning)
                if errors > 0 {
                    Text(narrow ? "\(errors) 错误" : "\(errors) 个错误").font(RFont.caption).foregroundStyle(RColor.err).fixedSize()
                }
                if warnings > 0 {
                    Text(narrow ? "\(warnings) 警告" : "\(warnings) 个警告").font(RFont.caption).foregroundStyle(RColor.warn).fixedSize()
                }
                Spacer(minLength: 4)
                if errors + warnings > 0 {
                    RChip(title: "只看问题", isOn: problemsOnly) { problemsOnly.toggle() }
                        .fixedSize()
                }
                Button {
                    finder.showFindBar()
                } label: {
                    Label("查找", systemImage: "magnifyingglass")
                }
                .buttonStyle(.rIcon(size: 26))
                .help("在日志中查找 (⌘F)")
                .disabled(output.isEmpty)
                Button {
                    PlatformBridge.copyToPasteboard(output.text)
                    toastManager.showToast(message: "已拷贝 \(output.lineCount) 行日志")
                } label: {
                    Label("拷贝日志", systemImage: "doc.on.doc")
                }
                .buttonStyle(.rIcon(size: 26))
                .help("拷贝日志")
                .disabled(output.isEmpty)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 40)
            .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }

            LogTextView(output: shown, finder: finder)
        }
        .background(RColor.sunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(RColor.line2, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// A later run of the same app, e.g. after 重新运行.
    private func newerRun(_ newer: RunRecord) -> some View {
        HStack(spacing: 6) {
            if newer.isRunning {
                ProgressView().controlSize(.mini)
                Text("正在重新运行…")
            } else {
                RDot(color: newer.failed ? RColor.errDot : RColor.okDot)
                Text(newer.failed ? "\(newer.relativeTime) 又运行了一次：失败" : "\(newer.relativeTime) 又运行了一次：成功，用时 \(newer.durationText)")
                Button("查看") { AppServices.shared.nav.selectedRun = newer.id }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.text)
            }
        }
        .font(RFont.small)
        .foregroundStyle(RColor.text2)
    }
}

// MARK: - Actions

@MainActor
enum RunActions {
    /// The app when the run was its primary script, so 应用 › 运行 (⌘↩) reruns the same thing.
    static func app(for record: RunRecord, app: AppModel?) -> AppModel? {
        guard let app, let primary = RunHistory.primaryScript(of: app),
              RunHistory.resolvedScriptURL(primary.script) == record.scriptURL else { return nil }
        return app
    }

    static func rerun(_ record: RunRecord, catalog: AppCatalog) {
        let app = record.appId.flatMap { catalog.appsByID[$0] }
        if let app = self.app(for: record, app: app) {
            AppServices.shared.run([app])
            return
        }
        let timeout = app?.scripts?.first { RunHistory.resolvedScriptURL($0.script) == record.scriptURL }?.timeout
        let script = RunScript(name: record.scriptName, script: record.scriptURL, timeout: timeout)
        let activity = RunActivity.shared
        activity.start(names: [record.appName])
        Task { @MainActor in
            let result = await RunHistory.shared.run(script, app: app)
            activity.advance(after: result)
        }
    }
}
