//
//  RelayMacApp.swift
//  RelayMac
//

import SDWebImage
import SwiftUI
import UniformTypeIdentifiers

@main
struct RelayMacApp: App {
    @NSApplicationDelegateAdaptor(RelayAppDelegate.self) private var appDelegate

    // Held, not observed: the scenes only hand them on, so their changes
    // (a J press, a fetch, a toast) never re-evaluate the scenes and window host.
    private let apiManager = ApiManager.shared
    private let boxModel = AppServices.shared.boxModel
    private let toastManager = AppServices.shared.toast
    private let catalog = AppServices.shared.catalog
    private let nav = AppServices.shared.nav

    init() {
        SDImageCache.shared.config.maxMemoryCost = 50 * 1024 * 1024
        LogManager.shared.log(.info, category: .app, "RelayMac launched")
    }

    var body: some Scene {
        Window("Relay", id: AppServices.mainWindowID) {
            MainWindowView()
                .environmentObject(apiManager)
                .environmentObject(boxModel)
                .environmentObject(toastManager)
                .environmentObject(catalog)
                .environment(nav)
                .onAppear {
                    if apiManager.isApiUrlSet(), !boxModel.isDataLoaded {
                        boxModel.fetchData()
                    }
                }
                .onOpenURL(perform: handleURL)
        }
        // 方向 D: no title bar or toolbar; the sidebar and the page panel draw everything,
        // and the window's ground drags it.
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1240, height: 800)
        .commands {
            // The sidebar toggle (⌃⌘S) lives in RelayMenuCommands: the sidebar isn't a NavigationSplitView.
            RelayMenuCommands(boxModel: boxModel, apiManager: apiManager, nav: nav, navMenu: nav.menu, catalog: catalog)
        }

        Window("键盘快捷键", id: "shortcuts") {
            KeyboardShortcutsView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            MacSettingsView()
                .themedAccent()
                .environmentObject(apiManager)
                .environmentObject(boxModel)
                .environmentObject(toastManager)
        }
    }

    private func handleURL(_ url: URL) {
        LogManager.shared.log(.info, category: .app, "onOpenURL: \(url.absoluteString)")
        if url.scheme == "relay" {
            handleDeepLink(url: url)
        } else {
            ImportActions.importBackup(from: url)
        }
    }

    private func handleDeepLink(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else { return }

        switch host {
        case "import":
            guard let subURL = components.queryItems?.first(where: { $0.name == "url" })?.value,
                  !subURL.isEmpty else {
                toastManager.showToast(message: "缺少订阅地址")
                return
            }
            guard apiManager.isApiUrlSet() else {
                toastManager.showToast(message: "请先配置 API 地址")
                return
            }
            toastManager.showLoading(message: "正在添加订阅…")
            Task { @MainActor in
                await boxModel.addAppSub(url: subURL)
                toastManager.hideLoading()
            }
        default:
            break
        }
    }
}

/// AppKit hooks SwiftUI scenes don't cover: the global hotkey and the quick panel.
final class RelayAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            ScriptNotifier.shared.start()
            TaskScheduler.shared.start()
            HotKeyCenter.shared.start()
            #if DEBUG
            SnapshotDriver.startIfRequested()
            PerfDriver.startIfRequested()
            #endif
        }
    }

    /// Quitting stops scheduled tasks; closing the window keeps Relay in the menu bar.
    /// Asked once per quit from ⌘Q or the menu, never on logout / restart / shutdown.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let scheduler = TaskScheduler.shared
            let quitReason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
            guard scheduler.isActive, scheduler.enabledCount > 0, quitReason == nil,
                  !UserDefaults.standard.bool(forKey: Self.skipQuitWarningKey) else { return .terminateNow }
            #if DEBUG
            if SnapshotDriver.isRunning || PerfDriver.isRunning { return .terminateNow }
            #endif
            let alert = NSAlert()
            alert.messageText = "退出后定时任务不会运行"
            alert.informativeText = "有 \(scheduler.enabledCount) 个定时任务。只关闭窗口的话，Relay 会留在菜单栏继续运行它们。"
            alert.addButton(withTitle: "退出")
            alert.addButton(withTitle: "取消")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "不再提醒"
            let answer = alert.runModal()
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: Self.skipQuitWarningKey)
            }
            return answer == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { TaskScheduler.shared.saveNow() }
    }

    private static let skipQuitWarningKey = "tasks.skipQuitWarning"

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MainActor.assumeIsolated { AppServices.shared.showMainWindow() }
        }
        return true
    }
}

/// Backup / JSON imports shared by Open…, drag-in files and `onOpenURL`.
@MainActor
enum ImportActions {
    static func importBackup(from url: URL) {
        let services = AppServices.shared
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url),
              let json = String(data: data, encoding: .utf8),
              !json.isEmpty else {
            services.toast.showToast(message: "文件读取失败")
            return
        }
        guard ApiManager.shared.isApiUrlSet() else {
            services.toast.showToast(message: "请先配置 BoxJS 地址")
            return
        }
        services.toast.showLoading(message: "正在导入备份…")
        Task { @MainActor in
            await services.boxModel.impGlobalBak(bakData: json)
            services.toast.hideLoading()
        }
    }

    static func chooseAndImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "选择要导入的 BoxJS 备份 JSON"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importBackup(from: url)
    }
}
