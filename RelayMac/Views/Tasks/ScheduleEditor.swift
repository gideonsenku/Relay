//
//  ScheduleEditor.swift
//  RelayMac
//
//  A task's schedule in words — 每天 08:00, 每 2 小时, 每周一三五 09:00 — or as a
//  cron expression; whatever is picked is written back as cron. Below it, the
//  next few runs, so a schedule is checked by reading when it will actually go.
//

import SwiftUI

struct ScheduleEditor: View {
    @Binding var cron: String

    enum Mode: Hashable { case daily, interval, weekly, custom }

    @State private var mode: Mode
    @State private var time: String
    /// Minutes.
    @State private var interval: Int
    /// 0 = Sunday … 6 = Saturday.
    @State private var weekdays: Set<Int>
    @State private var custom: String

    private static let intervals: [(value: Int, title: String)] = [
        (15, "15 分钟"), (30, "30 分钟"), (60, "1 小时"), (120, "2 小时"), (180, "3 小时"),
        (240, "4 小时"), (360, "6 小时"), (480, "8 小时"), (720, "12 小时"),
    ]
    /// Monday first, as a Chinese calendar reads.
    private static let weekdayOrder = [1, 2, 3, 4, 5, 6, 0]
    private static let weekdayNames = ["日", "一", "二", "三", "四", "五", "六"]

    init(cron: Binding<String>) {
        _cron = cron
        let parsed = Self.parse(cron.wrappedValue)
        _mode = State(initialValue: parsed.mode)
        _time = State(initialValue: parsed.time)
        _interval = State(initialValue: parsed.interval)
        _weekdays = State(initialValue: parsed.weekdays)
        _custom = State(initialValue: cron.wrappedValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RSegmented(selection: $mode, options: [(.daily, "每天"), (.interval, "每隔"), (.weekly, "每周"), (.custom, "Cron")])
            Group {
                switch mode {
                case .daily:
                    HStack(spacing: 8) {
                        Text("时间").foregroundStyle(RColor.text2)
                        timeField
                    }
                case .interval:
                    HStack(spacing: 8) {
                        Text("每隔").foregroundStyle(RColor.text2)
                        RSelect(selection: $interval, options: Self.intervals, minWidth: 110)
                        Text("运行一次").foregroundStyle(RColor.text2)
                    }
                case .weekly:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 4) {
                            ForEach(Self.weekdayOrder, id: \.self) { day in
                                RChip(title: Self.weekdayNames[day], isOn: weekdays.contains(day)) {
                                    if weekdays.contains(day) { weekdays.remove(day) } else { weekdays.insert(day) }
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Text("时间").foregroundStyle(RColor.text2)
                            timeField
                        }
                    }
                case .custom:
                    VStack(alignment: .leading, spacing: 6) {
                        RTextField(prompt: "分 时 日 月 周，例如 0 8 * * *", text: $custom, monospaced: true)
                            .frame(maxWidth: 320)
                        Text("五段（分 时 日 月 周）或六段（秒在最前），和代理工具里的写法一样。")
                            .font(RFont.caption)
                            .foregroundStyle(RColor.text2)
                    }
                }
            }
            .font(RFont.small)
            preview
        }
        .onChange(of: mode) { write() }
        .onChange(of: time) { write() }
        .onChange(of: interval) { write() }
        .onChange(of: weekdays) { write() }
        .onChange(of: custom) { write() }
    }

    private var timeField: some View {
        RTextField(prompt: "08:00", text: $time, monospaced: true, alignment: .center)
            .frame(width: 72)
    }

    /// The expression for what's picked; nil while it isn't valid yet.
    private var expression: String? {
        switch mode {
        case .daily:
            return Self.clock(time).map { "\($0.minute) \($0.hour) * * *" }
        case .interval:
            return interval < 60 ? "*/\(interval) * * * *" : (interval == 60 ? "0 * * * *" : "0 */\(interval / 60) * * *")
        case .weekly:
            guard let clock = Self.clock(time), !weekdays.isEmpty else { return nil }
            let days = weekdays.sorted().map(String.init).joined(separator: ",")
            return "\(clock.minute) \(clock.hour) * * \(days == "1,2,3,4,5" ? "1-5" : days)"
        case .custom:
            let text = custom.trimmingCharacters(in: .whitespaces)
            return CronSchedule(text) == nil ? nil : text
        }
    }

    private func write() {
        guard let expression, expression != cron else { return }
        cron = expression
        if mode != .custom { custom = expression }
    }

    @ViewBuilder
    private var preview: some View {
        if let expression, let schedule = CronSchedule(expression) {
            let upcoming = Self.upcoming(schedule, count: 3)
            Text(upcoming.isEmpty ? "这个时间表不会运行" : "接下来：" + upcoming.map { TaskTime.text($0) }.joined(separator: "、"))
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
                .monospacedDigit()
        } else {
            Text(problem)
                .font(RFont.caption)
                .foregroundStyle(RColor.err)
        }
    }

    private var problem: String {
        switch mode {
        case .daily: return "时间写成 08:00 这样"
        case .weekly: return weekdays.isEmpty ? "至少选一天" : "时间写成 08:00 这样"
        case .custom: return "看不懂这个 cron 表达式"
        case .interval: return ""
        }
    }

    static func upcoming(_ schedule: CronSchedule, count: Int, from date: Date = Date()) -> [Date] {
        var dates: [Date] = []
        var cursor = date
        while dates.count < count, let next = schedule.next(after: cursor) {
            dates.append(next)
            cursor = next
        }
        return dates
    }

    // MARK: Parsing

    /// "8:00", "08:00", "0800" → hour and minute.
    static func clock(_ text: String) -> (hour: Int, minute: Int)? {
        let digits = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "：", with: ":")
        let parts = digits.contains(":") ? digits.split(separator: ":").map(String.init)
            : (digits.count == 4 ? [String(digits.prefix(2)), String(digits.suffix(2))] : [])
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// The words for an expression this editor wrote (or one shaped the same); otherwise Cron.
    private static func parse(_ cron: String) -> (mode: Mode, time: String, interval: Int, weekdays: Set<Int>) {
        let fields = cron.split(separator: " ").map(String.init)
        let fallback = (Mode.custom, "08:00", 120, Set([1, 2, 3, 4, 5]))
        guard fields.count == 5, fields[2] == "*", fields[3] == "*" else { return fallback }
        let (minute, hour, weekday) = (fields[0], fields[1], fields[4])
        if minute.hasPrefix("*/"), hour == "*", weekday == "*", let n = Int(minute.dropFirst(2)), intervals.contains(where: { $0.value == n }) {
            return (.interval, "08:00", n, fallback.3)
        }
        if minute == "0", hour == "*", weekday == "*" { return (.interval, "08:00", 60, fallback.3) }
        if minute == "0", hour.hasPrefix("*/"), weekday == "*", let n = Int(hour.dropFirst(2)), intervals.contains(where: { $0.value == n * 60 }) {
            return (.interval, "08:00", n * 60, fallback.3)
        }
        guard let m = Int(minute), let h = Int(hour), (0...59).contains(m), (0...23).contains(h) else { return fallback }
        let time = String(format: "%02d:%02d", h, m)
        if weekday == "*" { return (.daily, time, 120, fallback.3) }
        let days: [Int]
        if weekday == "1-5" {
            days = [1, 2, 3, 4, 5]
        } else {
            days = weekday.split(separator: ",").compactMap { Int($0) }.map { $0 % 7 }
            guard days.count == weekday.split(separator: ",").count else { return fallback }
        }
        return (.weekly, time, 120, Set(days))
    }
}

// MARK: - New task

/// Picks an app's script and a schedule. Opened from 定时任务's 新建 and from an
/// app's 定时运行… (which picks the app already).
struct NewTaskSheet: View {
    var appID: String?
    let created: (ScheduledTask) -> Void

    @EnvironmentObject var catalog: AppCatalog
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var picked: Pick?
    @State private var cron = "0 8 * * *"

    struct Pick: Hashable {
        let appID: String
        let script: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("新建定时任务")
                    .font(RFont.title)
                    .foregroundStyle(RColor.text)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if appID == nil {
                RSearchField(prompt: "搜索应用", text: $query, width: nil, takesFind: false)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows, id: \.pick) { row in
                        scriptRow(row)
                    }
                    if rows.isEmpty {
                        Text(query.isEmpty ? "没有带脚本的应用" : "没有找到「\(query)」")
                            .font(RFont.small)
                            .foregroundStyle(RColor.text2)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 30)
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: appID == nil ? 260 : 150)
            .overlay(alignment: .top) { RColor.line2.frame(height: 1) }
            .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }

            VStack(alignment: .leading, spacing: 10) {
                RCaption("什么时候运行")
                ScheduleEditor(cron: $cron)
            }
            .padding(20)

            HStack {
                Text("Relay 开着（只在菜单栏也行）、Mac 醒着时运行；错过的会在当天补跑一次。")
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("取消") { dismiss() }
                    .buttonStyle(.rSecondary)
                    .keyboardShortcut(.cancelAction)
                Button("创建", action: create)
                    .buttonStyle(.rPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil || CronSchedule(cron) == nil)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(width: 520)
        .background(RColor.panel)
        .onAppear {
            if picked == nil { picked = rows.first?.pick }
        }
    }

    private struct Row {
        let app: AppModel
        let script: RunScript
        var pick: Pick { Pick(appID: app.id, script: script.script) }
    }

    private var rows: [Row] {
        let apps = appID.map { id in catalog.appsByID[id].map { [$0] } ?? [] } ?? catalog.groups.flatMap(\.apps)
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        var seen = Set<Pick>()
        return apps.flatMap { app -> [Row] in
            guard needle.isEmpty || app.name.lowercased().contains(needle) || app.id.lowercased().contains(needle) else { return [] }
            let scripts = [RunHistory.primaryScript(of: app)].compactMap { $0 } + (app.scripts ?? [])
            return scripts.map { Row(app: app, script: $0) }.filter { seen.insert($0.pick).inserted }
        }
    }

    private var selected: Row? {
        rows.first { $0.pick == picked }
    }

    private func scriptRow(_ row: Row) -> some View {
        let isOn = row.pick == picked
        return Button {
            picked = row.pick
        } label: {
            HStack(spacing: 10) {
                AppIconView(app: row.app, size: 22, isDark: IconDarkness.isDark(colorScheme: colorScheme))
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.app.name)
                        .font(RFont.bodyMedium)
                        .foregroundStyle(RColor.text)
                    Text(row.script.name == row.app.name ? URL(string: row.script.script)?.lastPathComponent ?? row.script.script : row.script.name)
                        .font(RFont.caption)
                        .foregroundStyle(RColor.text2)
                        .lineLimit(1)
                }
                Spacer()
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(RColor.text)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 42)
            .rHoverBackground(selected: isOn)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func create() {
        guard let row = selected, CronSchedule(cron) != nil else { return }
        created(ScheduledTask(appId: row.app.id, appName: row.app.name, scriptName: row.script.name,
                              script: row.script.script, timeout: row.script.timeout, cron: cron))
        dismiss()
    }
}
