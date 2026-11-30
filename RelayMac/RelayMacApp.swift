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

    @StateObject private var apiManager = ApiManager.shared
    @StateObject private var boxModel = AppServices.shared.boxModel
    @StateObject private var toastManager = AppServices.shared.toast
    @StateObject private var catalog = AppServices.shared.catalog
    @StateObject private var nav = AppServices.shared.nav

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
                .environmentObject(nav)
                .onAppear {
                    if apiManager.isApiUrlSet(), !boxModel.isDataLoaded {
                        boxModel.fetchData()
                    }
                }
                .onOpenURL(perform: handleURL)
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            RelayMenuCommands(boxModel: boxModel, apiManager: apiManager, nav: nav, catalog: catalog)
            SidebarCommands()
            // The inspector item lives in RelayMenuCommands (⌥⌘I); InspectorCommands would add a second one.
            ToolbarCommands()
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
            HotKeyCenter.shared.start()
            #if DEBUG
            SnapshotDriver.startIfRequested()
            PerfDriver.startIfRequested()
            #endif
        }
    }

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
