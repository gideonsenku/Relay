//
//  RunsSnapshot.swift
//  RelayMac
//
//  DEBUG only: the `rundetail` step of `SnapshotDriver`, and the sample runs
//  `-RelaySampleRuns YES` shows instead of the user's history (memory only;
//  see `RunHistory.isSample`).
//

#if DEBUG
import AppKit

extension SnapshotDriver {
    /// Opens a run's detail and writes `rundetail<suffix>.png` with `snapshotMain(to:)`,
    /// then the same page with the find bar open (`rundetail-find<suffix>.png`) and a
    /// successful run (`rundetail-ok<suffix>.png`).
    /// Never runs a real script to get a record: they are the user's own check-in scripts.
    static func snapshotRunDetail(into folder: URL, suffix: String) async {
        let nav = AppServices.shared.nav
        let runs = RunHistory.shared
        nav.go(.runs)
        try? await Task.sleep(for: .seconds(1))
        writeControlReport(to: folder.appendingPathComponent("runs-controls\(suffix).txt"))

        guard let failed = runs.records.first(where: \.failed) ?? runs.records.first else {
            try? "no run records (launch with -RelaySampleRuns YES)".write(
                to: folder.appendingPathComponent("rundetail\(suffix).txt"), atomically: true, encoding: .utf8)
            return
        }
        nav.open(.run(id: failed.id))
        try? await Task.sleep(for: .seconds(2))
        snapshotMain(to: folder.appendingPathComponent("rundetail\(suffix).png"))

        if let window = mainWindow, let textView = firstLogTextView(in: window.contentView?.superview) {
            window.makeFirstResponder(textView)
            let show = NSMenuItem()
            show.tag = NSTextFinder.Action.showFindInterface.rawValue
            textView.performTextFinderAction(show)
            try? await Task.sleep(for: .seconds(1))
            snapshotMain(to: folder.appendingPathComponent("rundetail-find\(suffix).png"))
            let hide = NSMenuItem()
            hide.tag = NSTextFinder.Action.hideFindInterface.rawValue
            textView.performTextFinderAction(hide)
        }

        if let ok = runs.records.first(where: { $0.succeeded == true }) {
            nav.go(.runs)
            nav.open(.run(id: ok.id))
            try? await Task.sleep(for: .seconds(2))
            snapshotMain(to: folder.appendingPathComponent("rundetail-ok\(suffix).png"))
        }
        nav.go(.runs)
    }

    /// Segmented controls (their labels don't show in snapshots when the selected
    /// segment is a glass layer) and whether the menu bar has Find shortcuts.
    private static func writeControlReport(to url: URL) {
        var lines: [String] = []
        func visit(_ view: NSView) {
            if let control = view as? NSSegmentedControl {
                let labels = (0..<control.segmentCount).map { control.label(forSegment: $0) ?? "<nil>" }
                lines.append("segments: \(labels) selected=\(control.selectedSegment)")
            }
            view.subviews.forEach(visit)
        }
        for window in NSApp.windows where window.isVisible {
            if let root = window.contentView?.superview ?? window.contentView { visit(root) }
        }
        func menuKeys(_ menu: NSMenu?) -> [String] {
            guard let menu else { return [] }
            return menu.items.flatMap { item -> [String] in
                var out = menuKeys(item.submenu)
                if ["f", "g", "G"].contains(item.keyEquivalent) {
                    out.append("menu \(item.title): ⌘\(item.keyEquivalent) mods=\(item.keyEquivalentModifierMask.rawValue)")
                }
                return out
            }
        }
        lines += menuKeys(NSApp.mainMenu)
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static func firstLogTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NSTextView, textView.usesFindBar, !textView.isEditable { return textView }
        for sub in view.subviews {
            if let found = firstLogTextView(in: sub) { return found }
        }
        return nil
    }
}

extension RunRecord {
    /// Made-up runs for layout checks. App ids are not real BoxJS apps and the
    /// script URLs point nowhere, so nothing here can reach the user's data.
    static func debugSamples(now: Date = Date()) -> [RunRecord] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func at(daysAgo: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: second, of: day) ?? day
        }
        func run(_ app: (id: String, name: String, file: String), _ date: Date, _ duration: Double, ok: Bool,
                 exception: String? = nil, output: String? = nil, trigger: Trigger = .manual,
                 session: String? = nil) -> RunRecord {
            RunRecord(
                id: UUID(), appId: app.id, appName: app.name, scriptName: app.name,
                scriptURL: "https://scripts.example/sample/\(app.file)", startedAt: date, duration: duration,
                succeeded: ok, exception: exception,
                output: output ?? okOutput(app.name, duration), trigger: trigger, host: "sample",
                session: session, env: "Surge"
            )
        }
        func okOutput(_ name: String, _ duration: Double) -> String {
            """

            🔔\(name), 开始!
            读取 Cookie 成功
            签到成功，获得 5 积分

            ==============📣系统通知📣==============
            \(name)
            签到成功：连续签到 12 天
            🔔\(name), 结束! 🕛 \(String(format: "%.2f", duration)) 秒
            """
        }
        let bili = (id: "sample.bilibili", name: "哔哩哔哩", file: "bilibili.js")
        let jd = (id: "sample.jd", name: "京东", file: "jd.js")
        let unicom = (id: "sample.10010", name: "中国联通", file: "10010.js")
        let music = (id: "sample.music", name: "网易云音乐", file: "neteasemusic.js")
        let failedOutput = """

        🔔哔哩哔哩, 开始!
        读取 Cookie：chavy_cookie_bilibili（1.4 KB）
        GET api.bilibili.com/x/web-interface/nav
        已登录 · 用户等级 5
        POST api.live.bilibili.com/sign/doSign
        [WARN] 请求 7 秒没有响应，继续等待
        [ERROR] 请求超时（15000 ms）

        ==============📣系统通知📣==============
        哔哩哔哩
        签到失败：请求超时
        🔔哔哩哔哩, 结束! 🕛 15.03 秒
        """
        return [
            run(bili, at(daysAgo: 0, 7, 5), 15.0, ok: false,
                exception: "请求超时：api.live.bilibili.com 15 秒内没有响应", output: failedOutput, session: "主账号"),
            run(jd, at(daysAgo: 0, 7, 0, 12), 1.8, ok: true, trigger: .hotkey, session: "主账号"),
            run(unicom, at(daysAgo: 0, 6, 58, 40), 2.4, ok: true, trigger: .quickPanel),
            run(bili, at(daysAgo: 1, 7, 5), 2.1, ok: true, session: "主账号"),
            run(music, at(daysAgo: 1, 7, 2), 0.6, ok: false,
                exception: "Cookie 已失效，请在网易云音乐里重新获取\nTypeError: undefined is not an object (evaluating 'resp.data.point')",
                output: "\n🔔网易云音乐, 开始!\n\n❗️网易云音乐, 错误!\nTypeError: undefined is not an object (evaluating 'resp.data.point')\n🔔网易云音乐, 结束! 🕛 0.61 秒"),
            run(jd, at(daysAgo: 1, 7, 0, 9), 1.9, ok: true, trigger: .hotkey, session: "主账号"),
            run(bili, at(daysAgo: 2, 7, 5), 2.3, ok: true, session: "主账号"),
            run(bili, at(daysAgo: 3, 7, 5), 2.0, ok: true, session: "主账号"),
            run(bili, at(daysAgo: 4, 7, 5), 15.0, ok: false, exception: "请求超时：api.live.bilibili.com 15 秒内没有响应",
                output: failedOutput, session: "主账号"),
            run(bili, at(daysAgo: 5, 7, 5), 2.2, ok: true, session: "主账号"),
            run(bili, at(daysAgo: 6, 7, 5), 1.9, ok: true, session: "主账号")
        ]
    }
}
#endif
