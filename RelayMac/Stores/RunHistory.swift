//
//  RunHistory.swift
//  RelayMac
//
//  BoxJS keeps no record of script runs, so Relay keeps its own: every script it
//  runs through `/api/runScript` (a button, ⌘↩, the quick panel or a global
//  hotkey) is recorded with its output, how long it took and whether it threw.
//  That backs the "上次运行" column, the 运行记录 page and its failure badge.
//  Runs started by the proxy tool's own schedule never reach Relay and are not
//  shown.
//

import Foundation
import SwiftUI

struct RunRecord: Identifiable, Codable, Equatable {
    enum Trigger: String, Codable {
        case manual, quickPanel, hotkey
        /// A scheduled task (local mode).
        case schedule

        var label: String {
            switch self {
            case .manual: return "手动"
            case .quickPanel: return "快速面板"
            case .hotkey: return "全局快捷键"
            case .schedule: return "定时"
            }
        }
    }

    let id: UUID
    let appId: String?
    let appName: String
    let scriptName: String
    let scriptURL: String
    let startedAt: Date
    var duration: TimeInterval
    /// `nil` while the request is in flight.
    var succeeded: Bool?
    var exception: String?
    var output: String?
    let trigger: Trigger
    /// BoxJS address the run went to, so records from another proxy tool stay apart.
    let host: String
    /// The app's current session when it ran (BoxJS `curSessions`), if it has one.
    var session: String? = nil
    /// The proxy tool BoxJS ran in (`syscfgs.env`).
    var env: String? = nil

    var isRunning: Bool { succeeded == nil }
    var failed: Bool { succeeded == false }

    var resultText: String {
        switch succeeded {
        case nil: return "运行中…"
        case true?: return "成功"
        case false?: return "失败"
        }
    }

    /// First line of the exception, for one-line summaries.
    var failureSummary: String? {
        exception?.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    /// Runs of the same app (or of the same script when it has no app) count as one series.
    var seriesKey: String { appId ?? scriptURL }

    /// "bilibili.js": the last path component of the script URL.
    var scriptFileName: String {
        let trimmed = scriptURL.split(separator: "?").first.map(String.init) ?? scriptURL
        let name = URL(string: trimmed)?.lastPathComponent ?? ""
        return name.isEmpty || name == "/" ? scriptURL : name
    }
}

@MainActor
final class RunHistory: ObservableObject {
    static let shared = RunHistory()

    /// Newest first.
    @Published private(set) var records: [RunRecord] = []
    /// Apps waiting for their turn in a batch (`AppServices.run` runs one at a
    /// time). They have no record yet, but their run buttons are already busy.
    @Published private(set) var queuedAppIDs: Set<String> = []

    private let limit = 300
    private let fileURL: URL
    /// DEBUG `-RelaySampleRuns YES`: sample records kept in memory only. Nothing is
    /// read from or written to the history file, and no script is sent to BoxJS.
    let isSample: Bool

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var dir = base.appendingPathComponent("Relay", isDirectory: true)
        #if DEBUG
        // `-RelayRunHistoryDir <dir>`: test runs keep their records out of the real history.
        if let path = UserDefaults.standard.string(forKey: "RelayRunHistoryDir"), !path.isEmpty {
            dir = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        fileURL = dir.appendingPathComponent("RunHistory.json")
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "RelaySampleRuns") {
            isSample = true
            records = RunRecord.debugSamples()
            return
        }
        #endif
        isSample = false
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
    }

    // MARK: Queries

    func last(appId: String) -> RunRecord? {
        records.first { $0.appId == appId }
    }

    func records(appId: String) -> [RunRecord] {
        records.filter { $0.appId == appId }
    }

    func isRunning(appId: String) -> Bool {
        records.contains { $0.appId == appId && $0.isRunning }
    }

    /// Running or waiting to run: the app's run buttons show 运行中… and ignore clicks.
    func isBusy(appId: String) -> Bool {
        queuedAppIDs.contains(appId) || isRunning(appId: appId)
    }

    /// One script of an app (or a script on its own) is running.
    func isRunning(scriptURL: String, appId: String?) -> Bool {
        records.contains { $0.scriptURL == scriptURL && $0.appId == appId && $0.isRunning }
    }

    func enqueue(_ appIDs: [String]) {
        let new = Set(appIDs).subtracting(queuedAppIDs)
        if !new.isEmpty { queuedAppIDs.formUnion(new) }
    }

    /// Failures since midnight whose app has not succeeded since.
    var unresolvedFailuresToday: [RunRecord] {
        let start = Calendar.current.startOfDay(for: Date())
        var seen = Set<String>()
        var out: [RunRecord] = []
        for record in records where record.startedAt >= start && !record.isRunning {
            let key = record.appId ?? record.scriptURL
            guard seen.insert(key).inserted else { continue }
            if record.failed { out.append(record) }
        }
        return out
    }

    func record(id: UUID) -> RunRecord? {
        records.first { $0.id == id }
    }

    /// Up to `count` finished runs of the record's series, ending with it, oldest first.
    func recentRuns(endingWith record: RunRecord, count: Int = 7) -> [RunRecord] {
        let series = records.filter { $0.seriesKey == record.seriesKey && !$0.isRunning && $0.startedAt <= record.startedAt }
        return Array(series.prefix(count).reversed())
    }

    /// The newest run of the record's series that started after it.
    func newerRun(than record: RunRecord) -> RunRecord? {
        records.first { $0.seriesKey == record.seriesKey && $0.startedAt > record.startedAt }
    }

    // MARK: Running

    /// The script an app's "运行" button runs: its own `script`, else its first listed one.
    static func primaryScript(of app: AppModel) -> RunScript? {
        if let script = app.script, !script.isEmpty {
            return RunScript(name: app.name, script: script, timeout: app.scriptTimeout)
        }
        return app.scripts?.first
    }

    @discardableResult
    func run(app: AppModel, trigger: RunRecord.Trigger = .manual) async -> RunRecord? {
        // Its turn has come; the running record inserted next (before any
        // suspension) takes over from the queue entry.
        if queuedAppIDs.contains(app.id) { queuedAppIDs.remove(app.id) }
        guard let script = Self.primaryScript(of: app) else { return nil }
        return await run(script, app: app, trigger: trigger)
    }

    @discardableResult
    func run(_ script: RunScript, app: AppModel?, trigger: RunRecord.Trigger = .manual) async -> RunRecord {
        let url = Self.resolvedScriptURL(script.script)
        let started = Date()
        let box = AppServices.shared.boxModel.boxData
        var record = RunRecord(
            id: UUID(),
            appId: app?.id,
            appName: app?.name ?? script.name,
            scriptName: script.name,
            scriptURL: url,
            startedAt: started,
            duration: 0,
            succeeded: nil,
            exception: nil,
            output: nil,
            trigger: trigger,
            host: ApiManager.shared.baseURL,
            session: app.flatMap { app in
                box.curSessions?[app.id].flatMap { id in box.sessions.first { $0.id == id }?.name.nilIfEmpty }
            },
            env: box.syscfgs?.env
        )
        insert(record)
        if isSample {
            record.succeeded = false
            record.exception = "示例运行记录模式不会把脚本发给 BoxJS"
            replace(record)
            return record
        }
        LogManager.shared.log(.info, category: .app, "run \(script.name) (\(trigger.rawValue))")

        do {
            let resp: ScriptResp = try await NetworkProvider.request(.runScript(url: url, timeout: script.timeout))
            record.exception = resp.exception
            record.output = resp.output
            record.succeeded = (resp.exception ?? "").isEmpty
        } catch {
            record.exception = "请求失败：\(error.localizedDescription)"
            record.succeeded = false
        }
        record.duration = Date().timeIntervalSince(started)
        replace(record)
        return record
    }

    func clear() {
        records.removeAll()
        save()
    }

    // MARK: Storage

    private func insert(_ record: RunRecord) {
        records.insert(record, at: 0)
        if records.count > limit { records.removeLast(records.count - limit) }
    }

    private func replace(_ record: RunRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            insert(record)
        }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([RunRecord].self, from: data) else { return }
        // A run cut off by quitting never finished; keep it, marked as failed.
        records = decoded.map { record in
            guard record.isRunning else { return record }
            var finished = record
            finished.succeeded = false
            finished.exception = "Relay 在脚本返回前退出了"
            return finished
        }
    }

    private func save() {
        guard !isSample else { return }
        let snapshot = records.filter { !$0.isRunning }
        let url = fileURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    static func resolvedScriptURL(_ raw: String) -> String {
        guard URL(string: raw)?.scheme == nil else { return raw }
        let baseURL = ApiManager.shared.baseURL
        return raw.hasPrefix("/") ? "\(baseURL)\(raw)" : "\(baseURL)/\(raw)"
    }
}

// MARK: - Display helpers

extension RunRecord {
    /// "07:05", "昨天", "11月27日".
    var shortTime: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(startedAt) { return startedAt.relayClock }
        if calendar.isDateInYesterday(startedAt) { return "昨天" }
        return startedAt.relayDay
    }

    var durationText: String {
        isRunning ? "—" : String(format: "%.1f 秒", duration)
    }

    /// "今天 07:05", "昨天 07:05", "11月27日 07:05".
    var relativeTime: String { startedAt.relayDateTime }

    /// "07:05:00", with the date in front when it isn't today.
    var startText: String {
        let clock = startedAt.relayClock + String(format: ":%02d", Calendar.current.component(.second, from: startedAt))
        return Calendar.current.isDateInToday(startedAt) ? clock : "\(startedAt.relayDay) \(clock)"
    }
}

extension Locale {
    /// The UI is Chinese whatever the system language, so dates follow it.
    static let relay = Locale(identifier: "zh_Hans_CN")
}

extension Date {
    /// The design's date-time: "今天 07:05", "昨天 21:04", "11月28日 21:04", and
    /// "2025年3月25日 00:03" outside this year. Built by hand because the zh_Hans
    /// format styles print "3/25 00:03".
    var relayDateTime: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return "今天 \(relayClock)" }
        if calendar.isDateInYesterday(self) { return "昨天 \(relayClock)" }
        return "\(relayDay) \(relayClock)"
    }

    /// "11月28日", with the year in front when it isn't this year.
    var relayDay: String {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day], from: self)
        let day = "\(parts.month ?? 1)月\(parts.day ?? 1)日"
        return calendar.isDate(self, equalTo: Date(), toGranularity: .year) ? day : "\(parts.year ?? 0)年\(day)"
    }

    /// "07:05", 24-hour.
    var relayClock: String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: self)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

#if DEBUG
extension RunHistory {
    /// Sample mode only (`-RelaySampleRuns YES`): shows `app` as running and
    /// `queued` as waiting, for the `running` snapshot step. Nothing reaches BoxJS.
    func debugShowRunning(_ app: AppModel, queued: [AppModel]) {
        guard isSample, let script = Self.primaryScript(of: app) else { return }
        insert(RunRecord(
            id: UUID(), appId: app.id, appName: app.name, scriptName: script.name,
            scriptURL: Self.resolvedScriptURL(script.script), startedAt: Date(), duration: 0,
            succeeded: nil, exception: nil, output: nil, trigger: .manual,
            host: ApiManager.shared.baseURL, session: nil, env: nil
        ))
        enqueue(queued.map(\.id))
    }
}
#endif
