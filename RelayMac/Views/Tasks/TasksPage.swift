//
//  TasksPage.swift
//  RelayMac
//
//  定时任务 (⌘4, local mode): the scheduled scripts on the left — when each runs
//  next, how its last run went, a switch to turn it off — and the chosen one on
//  the right: its schedule, 立即运行, and its recent runs. Connected to a proxy
//  tool's BoxJS, tasks don't run (the proxy tool has its own schedule); the page
//  says so and offers local mode.
//

import SwiftUI

struct TasksPage: View {
    @EnvironmentObject var catalog: AppCatalog
    @EnvironmentObject var apiManager: ApiManager
    @Environment(MacNavigator.self) var nav
    @ObservedObject private var scheduler = TaskScheduler.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showNew = false
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            RPageHeader(title: "定时任务", meta: scheduler.tasks.isEmpty ? nil : "\(scheduler.tasks.count) 个") {
                Spacer(minLength: 0)
                if !scheduler.tasks.isEmpty, apiManager.isLocal {
                    Button(scheduler.paused ? "继续" : "全部暂停") { scheduler.paused.toggle() }
                        .buttonStyle(.rSecondary)
                }
                Button {
                    showNew = true
                } label: {
                    Label("新建", systemImage: "plus")
                }
                .buttonStyle(.rPrimary)
            }
            if let notice {
                noticeBar(notice)
            }
            if scheduler.tasks.isEmpty {
                REmptyState(systemImage: "clock", title: "还没有定时任务",
                            message: "让应用的脚本按时自动运行，比如每天 08:00 签到。Relay 开着（只在菜单栏也行）、Mac 醒着时运行。") {
                    Button("新建定时任务") { showNew = true }
                        .buttonStyle(.rPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    list
                        .frame(width: 360)
                        .overlay(alignment: .trailing) { RColor.line2.frame(width: 1) }
                    if let task = selected {
                        TaskDetailPane(task: task)
                            .id(task.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        REmptyState(systemImage: "clock", title: "选一个定时任务", message: "左边选一个，看它的时间表和运行记录。")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .sheet(isPresented: $showNew) {
            NewTaskSheet { task in
                scheduler.add(task)
                nav.selectedTask = task.id
            }
            .themedAccent()
            .environmentObject(catalog)
            .environmentObject(AppServices.shared.boxModel)
            .environmentObject(ApiManager.shared)
        }
        .onAppear {
            if selected == nil { nav.selectedTask = scheduler.tasks.first?.id }
            listFocused = true
        }
    }

    private var selected: ScheduledTask? {
        nav.selectedTask.flatMap { scheduler.task(id: $0) }
    }

    // MARK: Notice

    private enum Notice { case notLocal, paused }

    private var notice: Notice? {
        guard !scheduler.tasks.isEmpty else { return apiManager.isLocal ? nil : .notLocal }
        if !apiManager.isLocal { return .notLocal }
        return scheduler.paused ? .paused : nil
    }

    private func noticeBar(_ notice: Notice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: notice == .paused ? "pause.circle" : "info.circle")
                .foregroundStyle(RColor.warn)
            Text(notice == .paused
                 ? "定时任务已全部暂停，到点不会运行，恢复后也不补跑暂停期间的。"
                 : "定时任务只在本机模式下运行。现在连着代理工具里的 BoxJS，代理工具有自己的定时，Relay 不会重复运行。")
                .font(RFont.small)
                .foregroundStyle(RColor.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if notice == .paused {
                Button("继续") { scheduler.paused = false }
                    .buttonStyle(.rSecondary)
            } else {
                Button("切换到本机") { DataSource.useLocal() }
                    .buttonStyle(.rSecondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(RColor.warnSoft)
        .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(scheduler.tasks) { task in
                    TaskRow(task: task, app: catalog.appsByID[task.appId], selected: task.id == nav.selectedTask,
                            isDark: IconDarkness.isDark(colorScheme: colorScheme)) {
                        nav.selectedTask = task.id
                        listFocused = true
                    }
                    .contextMenu {
                        Button("立即运行") { scheduler.runNow(task.id) }
                        Button(task.enabled ? "停用" : "启用") { scheduler.setEnabled(task.id, !task.enabled) }
                        Divider()
                        Button("删除", role: .destructive) { remove(task) }
                    }
                }
            }
            .padding(8)
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            move(by: press.key == .downArrow ? 1 : -1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "jkJK"), phases: [.down, .repeat]) { press in
            guard press.modifiers.subtracting(.capsLock).isEmpty, KeyboardPreferences.singleKeyShortcutsEnabled else { return .ignored }
            move(by: press.characters.lowercased() == "j" ? 1 : -1)
            return .handled
        }
    }

    private func move(by step: Int) {
        let tasks = scheduler.tasks
        guard !tasks.isEmpty else { return }
        let index = tasks.firstIndex { $0.id == nav.selectedTask } ?? (step > 0 ? -1 : tasks.count)
        nav.selectedTask = tasks[min(max(index + step, 0), tasks.count - 1)].id
    }

    private func remove(_ task: ScheduledTask) {
        let index = scheduler.tasks.firstIndex { $0.id == task.id } ?? 0
        scheduler.remove(task.id)
        if nav.selectedTask == task.id {
            let rest = scheduler.tasks
            nav.selectedTask = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
        }
    }
}

// MARK: - Row

private struct TaskRow: View {
    let task: ScheduledTask
    let app: AppModel?
    let selected: Bool
    let isDark: Bool
    let tap: () -> Void

    @ObservedObject private var scheduler = TaskScheduler.shared
    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let app {
                    AppIconView(app: app, size: 26, isDark: isDark)
                } else {
                    AppIconView(iconURL: nil, title: task.appName, seed: task.appId, size: 26)
                }
            }
            .opacity(task.enabled ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                Text(scheduler.displayName(task))
                    .font(RFont.bodyMedium)
                    .foregroundStyle(task.enabled ? RColor.text : RColor.text2)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if scheduler.busy.contains(task.id) {
                        ProgressView().controlSize(.mini)
                    } else if let ok = task.lastSucceeded {
                        RDot(color: ok ? RColor.okDot : RColor.errDot, size: 6)
                    }
                    Text(subtitle)
                        .lineLimit(1)
                }
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(get: { task.enabled }, set: { scheduler.setEnabled(task.id, $0) }))
                .toggleStyle(.rSwitch)
                .labelsHidden()
                .help(task.enabled ? "停用" : "启用")
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 52)
        .background(selected ? RSelectionTint.fill(palette, dark: colorScheme == .dark) : (hovering ? RColor.hover : .clear),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// "每天 08:00 · 下次 明天 08:00", or why it won't run.
    private var subtitle: String {
        let schedule = task.schedule?.summary ?? task.cron
        if scheduler.busy.contains(task.id) { return "\(schedule) · 运行中…" }
        guard task.enabled else { return "\(schedule) · 已停用" }
        guard let next = scheduler.nextRun(of: task) else { return schedule }
        return "\(schedule) · 下次 \(TaskTime.text(next, now: scheduler.now))"
    }
}

// MARK: - Detail

private struct TaskDetailPane: View {
    let task: ScheduledTask

    @EnvironmentObject var catalog: AppCatalog
    @ObservedObject private var scheduler = TaskScheduler.shared
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var cron: String
    @State private var confirmDelete = false

    init(task: ScheduledTask) {
        self.task = task
        _cron = State(initialValue: task.cron)
    }

    var body: some View {
        let app = catalog.appsByID[task.appId]
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(app: app)
                VStack(alignment: .leading, spacing: 10) {
                    RCaption("什么时候运行")
                    ScheduleEditor(cron: $cron)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .rCard()
                }
                if app == nil {
                    Text("订阅里已经没有这个应用了，任务仍按保存的脚本地址运行。")
                        .font(RFont.small)
                        .foregroundStyle(RColor.warn)
                }
                recentRuns
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        .onChange(of: cron) { _, cron in
            guard CronSchedule(cron) != nil, var current = scheduler.task(id: task.id), current.cron != cron else { return }
            current.cron = cron
            scheduler.update(current)
        }
        .confirmationDialog("删除这个定时任务？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                scheduler.remove(task.id)
                AppServices.shared.nav.selectedTask = scheduler.tasks.first?.id
            }
        } message: {
            Text("只删除时间表，应用和它的数据、运行记录都还在。")
        }
    }

    private func header(app: AppModel?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let app {
                    AppIconView(app: app, size: 40, isDark: IconDarkness.isDark(colorScheme: colorScheme))
                } else {
                    AppIconView(iconURL: nil, title: task.appName, seed: task.appId, size: 40)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(scheduler.displayName(task))
                    .font(RFont.title)
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                Text(meta)
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(task.script)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button {
                    scheduler.runNow(task.id)
                } label: {
                    RunButtonLabel(title: "立即运行", isRunning: scheduler.busy.contains(task.id), onAccentFill: true, spinnerSize: .mini)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.rPrimary)
                Menu {
                    if let app {
                        Button("打开「\(app.name)」") { AppServices.shared.nav.open(.app(id: app.id)) }
                    }
                    Button(task.enabled ? "停用" : "启用") { scheduler.setEnabled(task.id, !task.enabled) }
                    Button("拷贝脚本地址") { PlatformBridge.copyToPasteboard(task.script) }
                    Divider()
                    Button("删除…", role: .destructive) { confirmDelete = true }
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

    /// "bilibili.js · 已停用" / "bilibili.js · 下次 今天 08:00".
    private var meta: String {
        var parts = [URL(string: task.script)?.lastPathComponent ?? task.script]
        if !task.enabled {
            parts.append("已停用")
        } else if let next = scheduler.nextRun(of: task) {
            parts.append("下次 \(TaskTime.text(next, now: scheduler.now))")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var recentRuns: some View {
        let url = RunHistory.resolvedScriptURL(task.script)
        let records = runs.records.filter { $0.scriptURL == url && $0.appId == task.appId }.prefix(8)
        VStack(alignment: .leading, spacing: 8) {
            RCaption("最近运行")
            if records.isEmpty {
                Text("还没有运行过")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                        Button {
                            AppServices.shared.nav.open(.run(id: record.id))
                        } label: {
                            HStack(spacing: 10) {
                                if record.isRunning {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    RDot(color: record.failed ? RColor.errDot : RColor.okDot, size: 7)
                                }
                                Text(TaskTime.text(record.startedAt))
                                    .monospacedDigit()
                                    .foregroundStyle(RColor.text)
                                Text(record.trigger.label)
                                    .foregroundStyle(RColor.text2)
                                Text(record.isRunning ? "运行中…" : (record.failureSummary ?? "成功"))
                                    .foregroundStyle(record.failed ? RColor.err : RColor.text2)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(record.isRunning ? "" : record.durationText)
                                    .monospacedDigit()
                                    .foregroundStyle(RColor.text2)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(RColor.text2)
                            }
                            .font(RFont.small)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .top) {
                            if index > 0 { RColor.line2.frame(height: 1).padding(.leading, 12) }
                        }
                    }
                }
                .rCard()
            }
        }
    }
}

/// The sidebar row's trailing count: enabled tasks, or 暂停 / nothing outside local mode.
struct TasksSidebarCount: View {
    @ObservedObject private var scheduler = TaskScheduler.shared
    @EnvironmentObject var apiManager: ApiManager

    var body: some View {
        if apiManager.isLocal, scheduler.paused, !scheduler.tasks.isEmpty {
            Text("暂停")
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
        } else if apiManager.isLocal {
            SidebarCount(scheduler.enabledCount)
        }
    }

    @MainActor static var detail: String? {
        let scheduler = TaskScheduler.shared
        guard ApiManager.shared.isLocal else { return scheduler.tasks.isEmpty ? nil : "只在本机模式下运行" }
        if scheduler.paused, !scheduler.tasks.isEmpty { return "已暂停" }
        if let upcoming = scheduler.upcoming { return "下一个 \(TaskTime.text(upcoming.date))" }
        return nil
    }
}
