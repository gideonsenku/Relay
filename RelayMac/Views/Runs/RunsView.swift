//
//  RunsView.swift
//  RelayMac
//
//  Every script Relay ran, newest first, in one section per day. ⌘' jumps to
//  the next failure, ↩ or a double-click opens the run with its full log, J/K
//  move the selection like the app list.
//

import SwiftUI

struct RunsView: View {
    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @EnvironmentObject var catalog: AppCatalog
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.colorScheme) private var colorScheme

    enum Filter: String, CaseIterable, Identifiable {
        case all, failed
        var id: String { rawValue }
        var title: String { self == .all ? "全部" : "失败" }
    }

    @State private var filter: Filter = .all
    @State private var selection = Set<RunRecord.ID>()
    @State private var query = ""
    @State private var confirmClear = false

    var body: some View {
        Group {
            if runs.records.isEmpty {
                ContentUnavailableView {
                    Label("还没有运行记录", systemImage: "waveform.path.ecg")
                } description: {
                    Text("在 Relay 里运行的脚本会记录在这里：日志、用时和报错。代理工具按计划自动运行的脚本不经过 Relay，不会出现在这里。")
                }
            } else if records.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView {
                        Label("没有失败的运行", systemImage: "checkmark.circle")
                    } description: {
                        Text("Relay 记录的运行都成功了。")
                    } actions: {
                        Button("显示全部") { filter = .all }
                    }
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                table
            }
        }
        .navigationTitle("运行记录")
        .navigationSubtitle(subtitle)
        .searchable(text: $query, placement: .toolbar, prompt: "搜索应用或脚本")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("筛选", selection: $filter) {
                    ForEach(Filter.allCases) { filter in
                        Text(title(for: filter)).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .tint(nil)  // neutral selection, like the other filters; the theme tint is for switches and primary buttons
                .help("只看失败的运行")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                let selected = runs.records.filter { selection.contains($0.id) }
                let busy = !selected.isEmpty && selected.allSatisfy(isBusy)
                Button {
                    guard !busy else { return }
                    rerun(selection)
                } label: {
                    RunButtonLabel(title: "重新运行", systemImage: "arrow.clockwise", isRunning: busy)
                }
                .help(busy ? "所选脚本正在运行…" : "重新运行所选记录的脚本")
                .disabled(selection.isEmpty)

                Button {
                    confirmClear = true
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .help("清空运行记录")
                .disabled(runs.records.isEmpty)
            }
        }
        .rootFocusedSceneValue(\.runsCommands, RunsCommandContext(nextFailure: selectNextFailure))
        .confirmationDialog("清空全部运行记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { runs.clear() }
        } message: {
            Text("只删除 Relay 保存的记录，不影响 BoxJS 里的数据。")
        }
    }

    private var table: some View {
        Table(of: RunRecord.self, selection: $selection) {
            TableColumn("应用") { record in
                RunNameCell(record: record, app: record.appId.flatMap { catalog.appsByID[$0] },
                            isDark: IconDarkness.isDark(colorScheme: colorScheme))
                    .onAccentSelection()
            }
            .width(min: 180, ideal: 240)

            TableColumn("结果") { record in
                RunResultCell(record: record)
                    .onAccentSelection()
            }
            .width(min: 120, ideal: 320)

            TableColumn("时间") { record in
                Text(record.startedAt.relayClock)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .help(record.startedAt.relayDateTime)
                    .onAccentSelection()
            }
            .width(min: 44, ideal: 56, max: 80)

            TableColumn("用时") { record in
                Text(record.durationText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .onAccentSelection()
            }
            .width(min: 50, ideal: 64, max: 90)
            .alignment(.trailing)

            TableColumn("触发") { record in
                Text(record.trigger.label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .onAccentSelection()
            }
            .width(min: 72, ideal: 90, max: 120)
        } rows: {
            ForEach(days) { day in
                Section {
                    ForEach(day.records) { record in
                        TableRow(record)
                    }
                } header: {
                    DayHeader(day: day)
                }
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .accentTableSelection()
        .contextMenu(forSelectionType: RunRecord.ID.self) { ids in
            if let id = ids.first, ids.count == 1 {
                Button("查看详情") { nav.open(.run(id: id)) }
            }
            Button("重新运行") { rerun(ids) }
            if ids.count == 1, let id = ids.first, let record = runs.record(id: id),
               let appID = record.appId, catalog.appsByID[appID] != nil {
                Button("打开应用") { nav.open(.app(id: appID)) }
            }
            Divider()
            Button("拷贝日志") {
                let text = ids.compactMap { runs.record(id: $0) }.map { RunOutput($0).text }.joined(separator: "\n\n")
                PlatformBridge.copyToPasteboard(text)
            }
        } primaryAction: { ids in
            if let id = ids.first { nav.open(.run(id: id)) }
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "jk"), phases: [.down, .repeat]) { press in
            guard press.modifiers.isEmpty, KeyboardPreferences.singleKeyShortcutsEnabled else { return .ignored }
            moveSelection(by: press.characters == "j" ? 1 : -1)
            return .handled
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

    struct Day: Identifiable {
        let id: Date
        let records: [RunRecord]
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

    private func title(for filter: Filter) -> String {
        let count = filter == .all ? runs.records.count : runs.records.filter(\.failed).count
        return count > 0 ? "\(filter.title) \(count)" : filter.title
    }

    private var subtitle: String {
        let failures = runs.unresolvedFailuresToday.count
        let today = runs.records.filter { Calendar.current.isDateInToday($0.startedAt) }.count
        return failures > 0 ? "今天 \(today) 次 · \(failures) 个失败未处理" : "今天 \(today) 次"
    }

    // MARK: Actions

    private func selectNextFailure() {
        let list = records
        let start = list.firstIndex { selection.contains($0.id) }.map { $0 + 1 } ?? 0
        let ordered = Array(list[min(start, list.count)...]) + Array(list[..<min(start, list.count)])
        if let next = ordered.first(where: \.failed) {
            selection = [next.id]
        }
    }

    private func moveSelection(by step: Int) {
        let list = records
        guard !list.isEmpty else { return }
        let current = list.lastIndex { selection.contains($0.id) }
        let next = current.map { min(max($0 + step, 0), list.count - 1) } ?? (step > 0 ? 0 : list.count - 1)
        selection = [list[next].id]
    }

    /// The record's script is running, or waiting its turn as its app's script in a batch.
    private func isBusy(_ record: RunRecord) -> Bool {
        if runs.isRunning(scriptURL: record.scriptURL, appId: record.appId) { return true }
        guard let appID = record.appId, runs.queuedAppIDs.contains(appID),
              let app = catalog.appsByID[appID], let primary = RunHistory.primaryScript(of: app) else { return false }
        return RunHistory.resolvedScriptURL(primary.script) == record.scriptURL
    }

    private func rerun(_ ids: Set<RunRecord.ID>) {
        // Scripts already running are skipped, and each script runs once however many of its records are selected.
        var seen = Set<String>()
        let records = runs.records.filter {
            ids.contains($0.id) && !isBusy($0) && seen.insert("\($0.appId ?? "")\u{1}\($0.scriptURL)").inserted
        }
        var apps: [AppModel] = []
        var scripts: [(RunScript, AppModel?)] = []
        for record in records.reversed() {
            let app = record.appId.flatMap { catalog.appsByID[$0] }
            if let app, let primary = RunHistory.primaryScript(of: app),
               RunHistory.resolvedScriptURL(primary.script) == record.scriptURL {
                if !apps.contains(where: { $0.id == app.id }) { apps.append(app) }
            } else {
                let timeout = app?.scripts?.first { RunHistory.resolvedScriptURL($0.script) == record.scriptURL }?.timeout
                scripts.append((RunScript(name: record.scriptName, script: record.scriptURL, timeout: timeout), app))
            }
        }
        if !apps.isEmpty { AppServices.shared.run(apps) }
        guard !scripts.isEmpty else { return }
        Task { @MainActor in
            for (script, app) in scripts {
                await RunHistory.shared.run(script, app: app)
            }
        }
    }
}

// MARK: - Cells

private struct DayHeader: View {
    let day: RunsView.Day

    var body: some View {
        let failures = day.records.filter(\.failed).count
        HStack(spacing: 6) {
            Text(title)
            Text("\(day.records.count) 次")
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            if failures > 0 {
                Text("· \(failures) 次失败")
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day.id) { return "今天" }
        if calendar.isDateInYesterday(day.id) { return "昨天" }
        let weekday = day.id.formatted(Date.FormatStyle().weekday(.abbreviated).locale(.relay))
        return "\(day.id.relayDay) \(weekday)"
    }
}

private struct RunNameCell: View {
    let record: RunRecord
    let app: AppModel?
    let isDark: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let app {
                AppIconView(app: app, size: 32, isDark: isDark)
            } else {
                AppIconView(iconURL: nil, title: record.appName, seed: record.seriesKey, size: 32)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(record.appName)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(record.scriptName == record.appName ? record.scriptFileName : "\(record.scriptName) · \(record.scriptFileName)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct RunResultCell: View {
    let record: RunRecord
    /// `.increased` on a selected row of the focused table, where the fill is the accent colour.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        if record.isRunning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("运行中…").foregroundStyle(.secondary)
            }
        } else if record.failed {
            Label {
                Text(record.failureSummary ?? "失败")
                    .lineLimit(1)
                    .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(RunColors.errorText))
            } icon: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
            .help(record.exception ?? "")
        } else {
            Label {
                Text(RunOutput(record).notification?.replacingOccurrences(of: "\n", with: " · ") ?? "成功")
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
    }
}
