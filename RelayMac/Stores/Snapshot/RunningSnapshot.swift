//
//  RunningSnapshot.swift
//  RelayMac
//
//  DEBUG only: the `running` step of `SnapshotDriver` — the loading state of
//  the run buttons and the 等待运行 state of a batch. Needs `-RelaySampleRuns YES`
//  so the "running" record is fake and no script is sent to BoxJS.
//

#if DEBUG
import AppKit

extension SnapshotDriver {
    static func snapshotRunning(into folder: URL, suffix: String) async {
        let services = AppServices.shared
        let nav = services.nav
        let runs = RunHistory.shared
        let report = folder.appendingPathComponent("running\(suffix).txt")
        guard runs.isSample else {
            try? "skipped: launch with -RelaySampleRuns YES".write(to: report, atomically: true, encoding: .utf8)
            return
        }
        let apps = services.catalog.groups.flatMap(\.apps).filter { RunHistory.primaryScript(of: $0) != nil }
        guard let app = apps.first(where: { !($0.scripts ?? []).isEmpty }) ?? apps.first else { return }
        runs.debugShowRunning(app, queued: Array(apps.filter { $0.id != app.id }.prefix(2)))

        nav.go(.allApps)
        try? await Task.sleep(for: .seconds(2))
        snapshotMain(to: folder.appendingPathComponent("running-apps\(suffix).png"))

        nav.open(.app(id: app.id))
        try? await Task.sleep(for: .seconds(2))
        var lines = ["app panel open: \(nav.selectedApp == app.id)"]
        snapshotMain(to: folder.appendingPathComponent("running-app\(suffix).png"))
        // 设置 → 会话 → 脚本.
        PerfDriver.nextTab()
        PerfDriver.nextTab()
        try? await Task.sleep(for: .seconds(1.5))
        snapshotMain(to: folder.appendingPathComponent("running-scripts\(suffix).png"))

        if let record = runs.records.first(where: \.isRunning) {
            nav.open(.run(id: record.id))
            try? await Task.sleep(for: .seconds(2))
            lines.append("run selected: \(nav.selectedRun == record.id)")
            snapshotMain(to: folder.appendingPathComponent("running-rundetail\(suffix).png"))
        }
        try? lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
    }
}
#endif
