//
//  MenuBarItem.swift
//  RelayMac
//
//  在菜单栏显示 Relay (Settings › 键盘 › 应用内): Relay's glyph (`MenuBarIcon`),
//  turning while scripts run, with a menu of what's running, the next scheduled
//  task and the few things worth doing from there. Started with the hotkeys at
//  launch; follows the setting live.
//
//  With the item shown, closing the last window keeps Relay running in the menu
//  bar only — no Dock icon — so scheduled tasks and global shortcuts carry on;
//  opening a window brings the Dock icon back.
//

import AppKit
import Combine

@MainActor
final class MenuBarItem: NSObject, NSMenuDelegate {
    static let shared = MenuBarItem()

    static let enabledKey = "menuBar.showStatusItem"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private var item: NSStatusItem?
    private var observer: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()
    private var spinner: Timer?
    private var progress: CGFloat = 0

    func start() {
        update()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { MenuBarItem.shared.update() }
        }
        let history = RunHistory.shared
        Publishers.CombineLatest3(history.$records.map { $0.contains(where: \.isRunning) },
                                  history.$queuedAppIDs.map { !$0.isEmpty },
                                  TaskScheduler.shared.$busy.map { !$0.isEmpty })
            .map { $0 || $1 || $2 }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { running in MainActor.assumeIsolated { MenuBarItem.shared.setRunning(running) } }
            .store(in: &cancellables)
        // Windows coming and going decide whether Relay shows in the Dock.
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { note in
                    let closing = name == NSWindow.willCloseNotification ? note.object as? NSWindow : nil
                    MainActor.assumeIsolated { MenuBarItem.updateDockPresence(closing: closing) }
                }
                .store(in: &cancellables)
        }
    }

    private func update() {
        if Self.isEnabled {
            guard item == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = MenuBarIcon.image()
            item.button?.toolTip = "Relay"
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            self.item = item
            if spinner != nil { item.button?.image = MenuBarIcon.image(progress: progress) }
        } else if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            // Without the item, a closed window must leave a way back: the Dock icon.
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        }
    }

    // MARK: Running

    private func setRunning(_ running: Bool) {
        if running, spinner == nil {
            let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { _ in
                MainActor.assumeIsolated { MenuBarItem.shared.step() }
            }
            RunLoop.main.add(timer, forMode: .common)
            spinner = timer
            step()
        } else if !running, let spinner {
            spinner.invalidate()
            self.spinner = nil
            item?.button?.image = MenuBarIcon.image()
            item?.button?.toolTip = "Relay"
        }
    }

    private func step() {
        progress = (progress + 1.0 / 18).truncatingRemainder(dividingBy: 1)
        item?.button?.image = MenuBarIcon.image(progress: progress)
        item?.button?.toolTip = "Relay 正在运行脚本"
    }

    // MARK: Dock

    /// Menu bar only while no window is open (and the item is there to come back through).
    static func updateDockPresence(closing: NSWindow?) {
        let open = NSApp.windows.contains { window in
            window !== closing && !(window is NSPanel) && window.styleMask.contains(.titled)
                && (window.isVisible || window.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = open || !isEnabled ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular { NSApp.activate() }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, enabled: Bool = true) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = action == nil ? nil : self
            item.isEnabled = enabled && action != nil
            return item
        }

        for line in statusLines() {
            _ = add(line, nil, enabled: false)
        }
        if menu.items.count > 0 { menu.addItem(.separator()) }

        _ = add("打开 Relay", #selector(showWindow))
        _ = add("快速打开…", #selector(showQuickPanel))
        _ = add("运行全部签到", #selector(runFavorites))
        menu.addItem(.separator())
        let scheduler = TaskScheduler.shared
        _ = add("定时任务…", #selector(showTasks))
        if ApiManager.shared.isLocal, !scheduler.tasks.isEmpty {
            let pause = add("暂停定时任务", #selector(togglePause))
            pause.state = scheduler.paused ? .on : .off
        }
        menu.addItem(.separator())
        _ = add("设置…", #selector(showSettings))
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Relay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    /// What's running, and what runs next.
    private func statusLines() -> [String] {
        var lines: [String] = []
        let running = RunHistory.shared.records.filter(\.isRunning)
        if let first = running.first {
            lines.append(running.count == 1 ? "正在运行：\(first.appName)" : "正在运行 \(running.count) 个脚本")
        }
        let scheduler = TaskScheduler.shared
        guard ApiManager.shared.isLocal, scheduler.enabledCount > 0 else { return lines }
        if scheduler.paused {
            lines.append("定时任务已暂停")
        } else if let upcoming = scheduler.upcoming {
            lines.append("下一个：\(scheduler.displayName(upcoming.task)) · \(TaskTime.text(upcoming.date))")
        }
        return lines
    }

    @objc private func showWindow() {
        NSApp.unhide(nil)
        AppServices.shared.showMainWindow()
    }

    @objc private func showQuickPanel() {
        QuickPanelController.shared.show(mode: .global)
    }

    @objc private func runFavorites() {
        AppServices.shared.runFavorites(trigger: .manual)
    }

    @objc private func showTasks() {
        AppServices.shared.showMainWindow()
        AppServices.shared.nav.go(.tasks)
    }

    @objc private func togglePause() {
        TaskScheduler.shared.paused.toggle()
    }

    /// The SwiftUI Settings scene opens from the app menu's 设置… item.
    @objc private func showSettings() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let index = appMenu.items.firstIndex(where: {
                  $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command
              }) else { return }
        appMenu.performActionForItem(at: index)
    }
}

/// "今天 08:00", "明天 08:00", "12月3日 08:00", for next and last runs. Always 24-hour:
/// a 12-hour system locale without 上午/下午 would print midnight as 12:00.
enum TaskTime {
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    static func text(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = clock.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "今天 \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "明天 \(time)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 \(time)"
        }
        return day.string(from: date) + " " + time
    }
}
