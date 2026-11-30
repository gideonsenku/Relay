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
        var lines = ["app: toolbar \(toolbarText())"]
        snapshotMain(to: folder.appendingPathComponent("running-app\(suffix).png"))
        if let tabs = segmentedControl(firstLabel: "设置"),
           let index = (0..<tabs.segmentCount).first(where: { (tabs.label(forSegment: $0) ?? "").hasPrefix("脚本") }) {
            tabs.selectedSegment = index
            if let action = tabs.action { NSApp.sendAction(action, to: tabs.target, from: tabs) }
            try? await Task.sleep(for: .seconds(1.5))
            snapshotMain(to: folder.appendingPathComponent("running-scripts\(suffix).png"))
        }

        if let record = runs.records.first(where: \.isRunning) {
            nav.go(.runs)
            try? await Task.sleep(for: .seconds(1))
            nav.open(.run(id: record.id))
            try? await Task.sleep(for: .seconds(2))
            lines.append("run detail: toolbar \(toolbarText())")
            snapshotMain(to: folder.appendingPathComponent("running-rundetail\(suffix).png"))
        }
        try? lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
    }

    /// Titles and labels in the main window's toolbar (glass doesn't snapshot).
    private static func toolbarText() -> String {
        guard let toolbar = mainWindow?.toolbar else { return "-" }
        return toolbar.items.map { item in
            var parts = [item.label]
            if let view = item.view { parts.append(texts(in: view).joined(separator: "/")) }
            return parts.filter { !$0.isEmpty }.joined(separator: ":")
        }.filter { !$0.isEmpty }.joined(separator: " | ")
    }

    private static func texts(in view: NSView) -> [String] {
        var out: [String] = []
        if let label = view.accessibilityLabel(), !label.isEmpty { out.append(label) }
        if let control = view as? NSControl, !control.stringValue.isEmpty { out.append(control.stringValue) }
        if let button = view as? NSButton, !button.title.isEmpty { out.append(button.title) }
        for child in view.accessibilityChildren() ?? [] {
            if let element = child as? NSAccessibilityElement, let label = element.accessibilityLabel(), !label.isEmpty { out.append(label) }
        }
        view.subviews.forEach { out += texts(in: $0) }
        return out
    }

    private static func segmentedControl(firstLabel prefix: String) -> NSSegmentedControl? {
        guard let root = mainWindow?.contentView?.superview else { return nil }
        func find(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, !control.isHiddenOrHasHiddenAncestor, control.segmentCount > 0,
               (control.label(forSegment: 0) ?? "").hasPrefix(prefix) { return control }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return find(root)
    }
}
#endif
