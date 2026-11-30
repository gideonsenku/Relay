//
//  PerfDriver.swift
//  RelayMac
//
//  DEBUG only: `-RelayPerf <file>` repeats the interactions that should feel
//  instant (sidebar switches, segmented filters and tabs, J/K, push and pop)
//  and writes, per action, the main thread's CPU time and its longest stall
//  in the second after it. Run it under `xctrace` to see where the time goes.
//  The app quits when done.
//

#if DEBUG
import AppKit
import Darwin
import os
import QuartzCore
import SwiftUI

@MainActor
enum PerfDriver {
    /// Segmented controls the run looked for and didn't find (reported in the output).
    private static var missing = Set<String>()

    static func startIfRequested() {
        guard let path = UserDefaults.standard.string(forKey: "RelayPerf") else { return }
        Task { @MainActor in
            await run(output: URL(fileURLWithPath: path))
            NSApp.terminate(nil)
        }
    }

    private struct Sample {
        let name: String
        let cpu: Double
        let maxStall: Double
        let stalled: Double
    }

    private static func run(output: URL) async {
        let services = AppServices.shared
        let nav = services.nav
        for _ in 0..<40 where !services.boxModel.isDataLoaded {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(2))
        let monitor = StallMonitor()
        monitor.start()
        var samples: [Sample] = []

        let signposter = OSSignposter(subsystem: "net.sodion.relay.perf", category: .pointsOfInterest)
        func measure(_ name: String, settle: Double = 1.0, _ action: () -> Void) async {
            let cpu0 = monitor.mainThreadCPU()
            let t0 = CACurrentMediaTime()
            let interval = signposter.beginInterval("action", "\(name, privacy: .public)")
            action()
            try? await Task.sleep(for: .seconds(settle))
            signposter.endInterval("action", interval)
            let stalls = monitor.stalls(since: t0)
            samples.append(Sample(name: name, cpu: monitor.mainThreadCPU() - cpu0,
                                  maxStall: stalls.max() ?? 0, stalled: stalls.filter { $0 > 0.008 }.reduce(0, +)))
        }

        let sub = services.catalog.groups.first { $0.url != nil && !$0.apps.isEmpty }?.url
        var tour: [(String, SidebarItem)] = [("全部应用", .allApps), ("收藏", .favorites), ("运行记录", .runs), ("备份", .backups),
                                              ("全部应用", .allApps), ("日志", .logs), ("收藏", .favorites)]
        if let sub { tour.insert(("订阅", .subscription(sub)), at: 5) }
        for round in 1...2 {
            for (name, item) in tour {
                await measure("sidebar r\(round) → \(name)") { nav.go(item) }
                if round == 2 { await measure("idle on \(name)", settle: 2) {} }
            }
        }

        nav.go(.allApps)
        try? await Task.sleep(for: .seconds(1.5))
        for round in 1...2 {
            for index in [1, 2, 3, 0] {
                await measure("apps filter r\(round) → seg \(index)") { selectSegment(index, "全部 ") }
            }
        }

        if let window = SnapshotDriver.mainWindow, let table = firstTable(in: window.contentView?.superview) {
            window.makeFirstResponder(table)
            for step in 1...8 {
                await measure("apps J #\(step)", settle: 0.4) { send("j", keyCode: 38, to: window) }
            }
        }

        nav.go(.runs)
        try? await Task.sleep(for: .seconds(1.5))
        for round in 1...3 {
            await measure("runs filter r\(round) → 失败") { selectSegment(1, "全部") }
            await measure("runs filter r\(round) → 全部") { selectSegment(0, "全部") }
        }

        let app = services.catalog.groups.flatMap(\.apps).first { !($0.settings ?? []).isEmpty && !($0.scripts ?? []).isEmpty }
            ?? services.catalog.groups.flatMap(\.apps).first { !($0.settings ?? []).isEmpty }
        if let app {
            nav.go(.allApps)
            try? await Task.sleep(for: .seconds(1.5))
            for round in 1...3 {
                await measure("push app r\(round)", settle: 1.5) { nav.open(.app(id: app.id)) }
                await measure("pop app r\(round)") { nav.back() }
            }
            nav.open(.app(id: app.id))
            try? await Task.sleep(for: .seconds(2))
            await measure("idle on app detail", settle: 2) {}
            let count = segmentCount("设置")
            for round in 1...3 {
                for index in Array(1..<max(count, 1)) + [0] {
                    await measure("app tab r\(round) → seg \(index)") { selectSegment(index, "设置") }
                    if round == 1 { await measure("idle on app tab \(index)", settle: 2) {} }
                }
            }
        }

        monitor.stop()
        var lines = ["action\tmainCPU ms\tmax stall ms\tstalled ms"]
        if !missing.isEmpty { lines.append("MISSING segmented controls: \(missing.sorted())") }
        for sample in samples {
            lines.append(String(format: "%@\t%.0f\t%.0f\t%.0f", sample.name, sample.cpu * 1000, sample.maxStall * 1000, sample.stalled * 1000))
        }
        try? lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
    }

    // MARK: Driving controls

    /// The visible segmented control whose first segment starts with `prefix`, clicked like a user would.
    private static func segmentedControl(_ prefix: String) -> NSSegmentedControl? {
        guard let root = SnapshotDriver.mainWindow?.contentView?.superview else { return nil }
        func find(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, !control.isHiddenOrHasHiddenAncestor, control.segmentCount > 0,
               (control.label(forSegment: 0) ?? "").hasPrefix(prefix) { return control }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return find(root)
    }

    private static func segmentCount(_ prefix: String) -> Int { segmentedControl(prefix)?.segmentCount ?? 0 }

    private static func selectSegment(_ index: Int, _ prefix: String) {
        guard let control = segmentedControl(prefix), index < control.segmentCount else {
            missing.insert(prefix)
            return
        }
        control.selectedSegment = index
        if let action = control.action { NSApp.sendAction(action, to: control.target, from: control) }
    }

    private static func firstTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView, String(describing: type(of: table)).contains("TableView") { return table }
        for sub in view.subviews { if let found = firstTable(in: sub) { return found } }
        return nil
    }

    private static func send(_ characters: String, keyCode: UInt16, to window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) {
                window.sendEvent(event)
            }
        }
    }
}

/// Pings the main queue from a background thread; a ping's latency is how long
/// the main thread was busy before it got to it.
private final class StallMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var pings: [(sent: CFTimeInterval, latency: CFTimeInterval)] = []
    private var running = false
    private let mainThread: thread_act_t = pthread_mach_thread_np(pthread_self())

    func start() {
        running = true
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let sent = CACurrentMediaTime()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let latency = CACurrentMediaTime() - sent
                    self.lock.withLock { self.pings.append((sent, latency)) }
                    done.signal()
                }
                done.wait()
                usleep(2000)
            }
        }
    }

    func stop() { lock.withLock { running = false } }

    func stalls(since start: CFTimeInterval) -> [CFTimeInterval] {
        lock.withLock { pings.filter { $0.sent + $0.latency >= start }.map(\.latency) }
    }

    /// User + system CPU seconds the main thread has used so far.
    func mainThreadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(mainThread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
        let system = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
        return user + system
    }
}
#endif
