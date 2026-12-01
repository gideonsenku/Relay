//
//  TaskScheduler.swift
//  RelayMac
//
//  定时任务 (local mode): an app's script on a cron schedule, run by Relay while
//  it is open — the window or just the menu bar — and the Mac is awake. Tasks
//  live next to the local data (LocalMode.directory/tasks.json).
//
//  Every 20 s the scheduler looks at what came due since it last looked. A run
//  due in that window goes now; one missed while the Mac slept or Relay was
//  closed runs once, late, if it fell on the same day (a missed 08:00 check-in
//  still counts at 10:00, not tomorrow). Paused, or connected to a proxy tool's
//  BoxJS, nothing runs and nothing is owed later.
//
//  Due tasks run one at a time, through RunHistory like any other run.
//

import AppKit
import Combine

struct ScheduledTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var appId: String
    /// As when the task was made; the catalog's current name wins where the app still exists.
    var appName: String
    var scriptName: String
    var script: String
    var timeout: Double?
    var cron: String
    var enabled = true
    var createdAt = Date()
    /// Runs scheduled before this aren't caught up (set when created, enabled or rescheduled).
    var activeSince = Date()
    var lastRunAt: Date?
    var lastSucceeded: Bool?
    var lastRecordID: UUID?

    var schedule: CronSchedule? { CronSchedule(cron) }
    var runScript: RunScript { RunScript(name: scriptName, script: script, timeout: timeout) }
}

@MainActor
final class TaskScheduler: ObservableObject {
    static let shared = TaskScheduler()

    @Published private(set) var tasks: [ScheduledTask] = []
    @Published var paused = false {
        didSet {
            guard paused != oldValue else { return }
            checkedUntil = Date()
            save()
            updatePower()
        }
    }
    /// Tasks running or waiting their turn.
    @Published private(set) var busy: Set<UUID> = []
    /// Moves on every check, so "下次运行" texts stay current.
    @Published private(set) var now = Date()

    private var checkedUntil = Date()
    private var queue: [(task: UUID, trigger: RunRecord.Trigger)] = []
    private var draining = false
    private var timer: Timer?
    private var keepAwake: NSObjectProtocol?
    private var runningActivity: NSObjectProtocol?
    private var lastSaved = Date.distantPast
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    private var fileURL: URL { LocalMode.shared.directory.appendingPathComponent("tasks.json") }

    /// Whether tasks run: local mode, not paused.
    var isActive: Bool { ApiManager.shared.isLocal && !paused }

    var enabledCount: Int { tasks.filter(\.enabled).count }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        load()
        let timer = Timer(timeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { TaskScheduler.shared.tick() }
        }
        timer.tolerance = 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { _ in MainActor.assumeIsolated { TaskScheduler.shared.tick() } }
            .store(in: &cancellables)
        ApiManager.shared.$apiUrl
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { _ in
                MainActor.assumeIsolated {
                    let scheduler = TaskScheduler.shared
                    // Switching modes owes nothing for the time spent in the other one.
                    scheduler.checkedUntil = Date()
                    scheduler.updatePower()
                }
            }
            .store(in: &cancellables)
        updatePower()
        tick()
    }

    /// Before quitting: remember how far the schedule was checked.
    func saveNow() {
        save()
    }

    // MARK: Editing

    func add(_ task: ScheduledTask) {
        var task = task
        task.activeSince = Date()
        tasks.append(task)
        changed()
    }

    func update(_ task: ScheduledTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        var task = task
        let old = tasks[index]
        if task.cron != old.cron || (task.enabled && !old.enabled) { task.activeSince = Date() }
        tasks[index] = task
        changed()
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard var task = tasks.first(where: { $0.id == id }), task.enabled != enabled else { return }
        task.enabled = enabled
        update(task)
    }

    func remove(_ id: UUID) {
        tasks.removeAll { $0.id == id }
        changed()
    }

    func task(id: UUID) -> ScheduledTask? {
        tasks.first { $0.id == id }
    }

    private func changed() {
        save()
        updatePower()
        now = Date()
    }

    // MARK: When

    func nextRun(of task: ScheduledTask) -> Date? {
        guard task.enabled else { return nil }
        return task.schedule?.next(after: now)
    }

    /// The soonest enabled task, for the menu bar.
    var upcoming: (task: ScheduledTask, date: Date)? {
        tasks.compactMap { task in nextRun(of: task).map { (task, $0) } }.min { $0.1 < $1.1 }
    }

    private func tick() {
        let now = Date()
        self.now = now
        guard isActive else {
            checkedUntil = now
            return
        }
        var due: [ScheduledTask] = []
        for task in tasks where task.enabled && !busy.contains(task.id) {
            guard let schedule = task.schedule,
                  let last = schedule.last(after: max(checkedUntil, task.activeSince), upTo: now) else { continue }
            let late = now.timeIntervalSince(last)
            if late <= 90 {
                due.append(task)
            } else if Calendar.current.isDate(last, inSameDayAs: now) {
                appLog(.info, category: .app, "[定时] \(task.appName) 错过了 \(TaskTime.text(last, now: now))，现在补跑")
                due.append(task)
            } else {
                appLog(.info, category: .app, "[定时] \(task.appName) 错过了 \(TaskTime.text(last, now: now))，已不是当天，跳过")
            }
        }
        checkedUntil = now
        if !due.isEmpty {
            due.forEach { enqueue($0.id, trigger: .schedule) }
            save()
        } else if now.timeIntervalSince(lastSaved) > 300 {
            save()
        }
    }

    // MARK: Running

    /// Runs a task now (立即运行), in line with scheduled ones.
    func runNow(_ id: UUID) {
        enqueue(id, trigger: .manual)
    }

    private func enqueue(_ id: UUID, trigger: RunRecord.Trigger) {
        guard !busy.contains(id), let task = task(id: id) else { return }
        busy.insert(id)
        queue.append((id, trigger))
        // The sidebar's activity card, shared with other runs.
        let activity = RunActivity.shared
        if let batch = activity.batch, !batch.finished {
            activity.append(names: [displayName(task)])
        } else {
            activity.start(names: [displayName(task)])
        }
        if !draining {
            draining = true
            Task { await drain() }
        }
    }

    private func drain() async {
        // A run started shouldn't be cut short by the Mac going to sleep when idle.
        runningActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                reason: "Relay 正在运行定时任务")
        let services = AppServices.shared
        let activity = RunActivity.shared
        while !queue.isEmpty {
            let (id, trigger) = queue.removeFirst()
            guard let task = task(id: id) else {
                busy.remove(id)
                activity.advance(after: nil)
                continue
            }
            let app = services.catalog.appsByID[task.appId]
            let record = await RunHistory.shared.run(task.runScript, app: app, trigger: trigger)
            if var current = self.task(id: id) {
                current.lastRunAt = record.startedAt
                current.lastSucceeded = record.succeeded
                current.lastRecordID = record.id
                if let index = tasks.firstIndex(where: { $0.id == id }) { tasks[index] = current }
            }
            busy.remove(id)
            activity.advance(after: record)
            if record.failed, trigger == .schedule {
                ScriptNotifier.shared.taskFailed(name: displayName(task), record: record)
            }
            save()
        }
        // Scripts write their results into BoxJS data.
        services.boxModel.fetchData()
        if let runningActivity { ProcessInfo.processInfo.endActivity(runningActivity) }
        runningActivity = nil
        draining = false
    }

    /// The app's name, and the script's when it isn't the app's main one.
    func displayName(_ task: ScheduledTask) -> String {
        let name = AppServices.shared.catalog.appsByID[task.appId]?.name ?? task.appName
        return task.scriptName.isEmpty || task.scriptName == name || task.scriptName == task.appName
            ? name : "\(name) · \(task.scriptName)"
    }

    // MARK: Power

    /// While tasks may come due, keep App Nap from delaying the timer (the menu
    /// bar app has no window to keep it awake) and macOS from quitting it as idle.
    /// The Mac itself may still sleep; tasks missed then are caught up on waking.
    private func updatePower() {
        let wanted = isActive && enabledCount > 0
        if wanted, keepAwake == nil {
            keepAwake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                              reason: "Relay 定时任务")
        } else if !wanted, let keepAwake {
            ProcessInfo.processInfo.endActivity(keepAwake)
            self.keepAwake = nil
        }
    }

    // MARK: Storage

    private struct File: Codable {
        var tasks: [ScheduledTask]
        var checkedUntil: Date
        var paused: Bool
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let file = try decoder.decode(File.self, from: data)
            tasks = file.tasks
            checkedUntil = min(file.checkedUntil, Date())
            paused = file.paused
        } catch {
            appLog(.error, category: .app, "[定时] tasks.json 读不出来：\(error)")
        }
    }

    private func save() {
        lastSaved = Date()
        let file = File(tasks: tasks, checkedUntil: checkedUntil, paused: paused)
        let url = fileURL
        guard let data = try? Self.encoder.encode(file) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            appLog(.error, category: .app, "[定时] 保存失败：\(error)")
        }
    }
}
