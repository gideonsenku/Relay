//
//  PerfDriver.swift
//  RelayMac
//
//  DEBUG only: `-RelayPerf <file>` repeats the interactions that should feel
//  instant (sidebar switches, J on the lists, opening and closing the app panel, its tabs,
//  ⌃⌘S to the icon rail and back, sidebar tips, window resizes, the run's ⌘J panel, ⌘K)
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

    static var isRunning: Bool {
        UserDefaults.standard.string(forKey: "RelayPerf") != nil || UserDefaults.standard.string(forKey: "RelayPerfLoop") != nil
    }

    static func startIfRequested() {
        if let scenario = UserDefaults.standard.string(forKey: "RelayPerfLoop") {
            Task { @MainActor in await loop(scenario) }
            return
        }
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
        let savedFrame = SnapshotDriver.mainWindow?.frame ?? .zero

        let signposter = OSSignposter(subsystem: "net.sodion.relay.perf", category: .pointsOfInterest)
        func measure(_ name: String, settle: Double = 1.0, _ action: () -> Void) async {
            let cpu0 = monitor.mainThreadCPU()
            let t0 = CACurrentMediaTime()
            FileHandle.standardError.write(Data("perf: \(name)\n".utf8))
            let interval = signposter.beginInterval("action", "\(name, privacy: .public)")
            action()
            try? await Task.sleep(for: .seconds(settle))
            signposter.endInterval("action", interval)
            let stalls = monitor.stalls(since: t0)
            samples.append(Sample(name: name, cpu: monitor.mainThreadCPU() - cpu0,
                                  maxStall: stalls.max() ?? 0, stalled: stalls.filter { $0 > 0.008 }.reduce(0, +)))
        }

        /// Narrower by 240 pt and back, twice: pages that size by the window re-lay out.
        func resizes(_ page: String) async {
            guard let window = SnapshotDriver.mainWindow else { return }
            let frame = window.frame
            for round in 1...2 {
                await measure("resize \(page) narrower r\(round)", settle: 0.6) {
                    window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width - 240, height: frame.height), display: true)
                }
                await measure("resize \(page) back r\(round)", settle: 0.6) { window.setFrame(frame, display: true) }
            }
        }

        let sub = services.catalog.groups.first { $0.url != nil && !$0.apps.isEmpty }?.url
        var tour: [(String, SidebarItem)] = [("全部应用", .allApps), ("收藏", .favorites), ("运行记录", .runs), ("备份", .backups),
                                              ("全部应用", .allApps), ("日志", .logs), ("AI 助手", .assistant), ("脚本", .scripts),
                                              ("数据", .data), ("收藏", .favorites)]
        if let sub { tour.insert(("订阅", .subscription(sub)), at: 5) }
        for round in 1...2 {
            for (name, item) in tour {
                await measure("sidebar r\(round) → \(name)") { nav.go(item) }
                if round == 2 { await measure("idle on \(name)", settle: 2) {} }
            }
        }

        // The saved conversation (with a table) when `-RelayAssistantDir` points at a sample.
        if UserDefaults.standard.string(forKey: "RelayAssistantDir") != nil, let latest = services.assistant.history.first {
            nav.go(.assistant)
            try? await Task.sleep(for: .seconds(1))
            await measure("assistant open conversation", settle: 1.5) { services.assistant.open(latest.id) }
            await measure("idle on conversation", settle: 2) {}
            await resizes("assistant")
        }

        nav.go(.allApps)
        try? await Task.sleep(for: .seconds(1.5))
        if let window = SnapshotDriver.mainWindow {
            window.makeKeyAndOrderFront(nil)
            for step in 1...8 {
                await measure("apps J #\(step)", settle: 0.4) { send("j", keyCode: 38, to: window) }
            }
        }

        // The rail and the tips, with an app's panel open.
        await resizes("apps + panel")
        for round in 1...2 {
            await measure("collapse sidebar r\(round)") { nav.sidebarExpanded = false }
            for title in ["应用", "运行记录", "AI 助手", "脚本"] {
                await measure("rail tip → \(title)", settle: 0.3) { SidebarTips.shared.show(titled: title) }
            }
            SidebarTips.shared.hideForSnapshot()
            await measure("expand sidebar r\(round)") { nav.sidebarExpanded = true }
        }

        nav.go(.runs)
        try? await Task.sleep(for: .seconds(1.5))
        if let window = SnapshotDriver.mainWindow {
            for step in 1...6 {
                await measure("runs J #\(step)", settle: 0.4) { send("j", keyCode: 38, to: window) }
            }
        }
        for round in 1...2 {
            await measure("run ⌘J panel open r\(round)", settle: 1.5) { services.assistantPage.runPanelShown = true }
            await measure("run ⌘J panel close r\(round)") { services.assistantPage.runPanelShown = false }
        }
        for round in 1...2 {
            await measure("⌘K show r\(round)") { QuickPanelController.shared.show(mode: .inApp) }
            await measure("⌘K hide r\(round)") { QuickPanelController.shared.hide() }
        }

        let app = services.catalog.groups.flatMap(\.apps).first { !($0.settings ?? []).isEmpty && !($0.scripts ?? []).isEmpty }
            ?? services.catalog.groups.flatMap(\.apps).first { !($0.settings ?? []).isEmpty }
        if let app {
            nav.go(.allApps)
            nav.selectedApp = nil
            try? await Task.sleep(for: .seconds(1.5))
            for round in 1...3 {
                await measure("open panel r\(round)", settle: 1.5) { nav.selectedApp = app.id }
                await measure("close panel r\(round)") { nav.selectedApp = nil }
            }
            nav.selectedApp = app.id
            try? await Task.sleep(for: .seconds(2))
            await measure("idle on app panel", settle: 2) {}
            for round in 1...3 {
                for step in 1...5 {
                    await measure("app tab r\(round) → ⌃⇥ #\(step)") { nextTab() }
                    if round == 1 { await measure("idle on app tab \(step)", settle: 2) {} }
                }
            }
        }

        monitor.stop()
        if let window = SnapshotDriver.mainWindow { window.setFrame(savedFrame, display: true) }
        var lines = ["action\tmainCPU ms\tmax stall ms\tstalled ms"]
        for sample in samples {
            lines.append(String(format: "%@\t%.0f\t%.0f\t%.0f", sample.name, sample.cpu * 1000, sample.maxStall * 1000, sample.stalled * 1000))
        }
        try? lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
    }

    // MARK: Loops

    /// `-RelayPerfLoop <scenario>` repeats one interaction for 40 s so `sample <pid>`
    /// can see where its time goes: apps-j (J then K), sidebar (应用 ⇄ 运行记录), scripts (应用 ⇄ 脚本),
    /// panel (open / close an app), rail (⌃⌘S both ways), runs-j.
    private static func loop(_ scenario: String) async {
        let services = AppServices.shared
        let nav = services.nav
        for _ in 0..<40 where !services.boxModel.isDataLoaded {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(2))
        let app = services.catalog.groups.flatMap(\.apps).first { !($0.settings ?? []).isEmpty }
        nav.go(scenario == "runs-j" ? .runs : .allApps)
        if scenario == "apps-j" { nav.selectedApp = app?.id }
        try? await Task.sleep(for: .seconds(1.5))
        FileHandle.standardError.write(Data("perf loop: \(scenario) start\n".utf8))
        let end = Date().addingTimeInterval(40)
        var flip = false
        while Date() < end {
            flip.toggle()
            switch scenario {
            case "apps-j", "runs-j":
                if let window = SnapshotDriver.mainWindow {
                    send(flip ? "j" : "k", keyCode: flip ? 38 : 40, to: window)
                }
                try? await Task.sleep(for: .milliseconds(120))
            case "sidebar":
                nav.go(flip ? .runs : .allApps)
                try? await Task.sleep(for: .milliseconds(400))
            case "scripts":
                nav.go(flip ? .scripts : .allApps)
                try? await Task.sleep(for: .milliseconds(600))
            case "panel":
                nav.selectedApp = flip ? app?.id : nil
                try? await Task.sleep(for: .milliseconds(500))
            case "rail":
                withAnimation(.easeOut(duration: 0.2)) { nav.sidebarExpanded = !flip }
                try? await Task.sleep(for: .milliseconds(500))
            default:
                return
            }
        }
        FileHandle.standardError.write(Data("perf loop: done\n".utf8))
        NSApp.terminate(nil)
    }

    // MARK: Driving controls

    /// ⌃⇥ through the menu bar (应用 › 下一个标签页), as the key would.
    static func nextTab() {
        guard let window = SnapshotDriver.mainWindow,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                                           isARepeat: false, keyCode: 48) else { return }
        _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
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
