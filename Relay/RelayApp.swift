//
//  RelayApp.swift
//  Relay
//
//  Created by Senku on 7/3/24.
//

import SDWebImage
import SwiftUI
import UIKit

@main
struct RelayApp: App {
    @StateObject private var toastManager = ToastManager()
    @StateObject var boxModel = BoxJsViewModel()
    @StateObject private var apiManager = ApiManager.shared
    @StateObject private var assistant = AssistantViewModel()
    init() {
        if #unavailable(iOS 26.0) {
            let tabBarAppearance = UITabBarAppearance()
            tabBarAppearance.configureWithTransparentBackground()
            tabBarAppearance.backgroundColor = .clear
            UITabBar.appearance().standardAppearance = tabBarAppearance
            UITabBar.appearance().scrollEdgeAppearance = tabBarAppearance
            UITabBar.appearance().isTranslucent = true
        }

        if #available(iOS 26.0, *) {
            // Unselected tab icons/labels (selected uses SwiftUI `.tint` on `TabView`).
            UITabBar.appearance().unselectedItemTintColor = NEBoxTabBarPalette.unselectedUIKit
            UITabBar.appearance().tintColor = NEBoxTabBarPalette.selectedUIKit
        }

        // Navigation bars keep the system's appearance: Liquid Glass with a soft scroll
        // edge on iOS 26 (see `relaySoftScrollEdge`), and before that transparent at the
        // top with the default material once content scrolls under.

        // Limit SDWebImage memory cache to ~50 MB to avoid memory spikes when
        // many subscription/app icons are loaded at once.
        let imageCache = SDImageCache.shared
        imageCache.config.maxMemoryCost = 50 * 1024 * 1024

        LogManager.shared.log(.info, category: .app, "App launched")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .relayThemedAccent()
                .environmentObject(apiManager)
                .environmentObject(toastManager)
                .environmentObject(boxModel)
                .environmentObject(assistant)
                // Also injected as a plain environment value so views presented
                // in sheets (which may not inherit environment objects) can read
                // it optionally — see `RelayPageBackground`.
                .environment(\.relayBoxModel, boxModel)
                .overlay {
                    GlobalLoadingOverlay(toastManager: toastManager)
                }
                .animation(.easeInOut(duration: 0.2), value: toastManager.loadingMessage != nil)
                .onAppear {
                    boxModel.toastManager = toastManager
                    assistant.boxModel = boxModel
                    assistant.resumePendingResponse()
                    CloudSync.shared.start(boxModel: boxModel)
                    if apiManager.isApiUrlSet() {
                        DispatchQueue.main.async {
                            boxModel.fetchData()
                        }
                    }
                }
                .onOpenURL { url in
                    if url.scheme == "relay" {
                        handleDeepLink(url: url)
                    } else {
                        handleIncomingFile(url: url)
                    }
                }
        }
    }

    private func handleDeepLink(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else { return }

        switch host {
        case "assistant":
            if let value = components.queryItems?.first(where: { $0.name == "conversation" })?.value,
               let conversationID = UUID(uuidString: value) {
                assistant.open(conversationID)
                assistant.resumePendingResponse()
            }
            boxModel.pendingDeepLinkTab = 4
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
            boxModel.pendingDeepLinkTab = 1
            toastManager.showLoading(message: "正在添加订阅…")
            Task {
                await boxModel.addAppSub(url: subURL)
                toastManager.hideLoading()
            }
        default:
            break
        }
    }

    private func handleIncomingFile(url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url),
              let jsonString = String(data: data, encoding: .utf8),
              !jsonString.isEmpty else {
            toastManager.showToast(message: "文件读取失败")
            return
        }

        guard apiManager.isApiUrlSet() else {
            toastManager.showToast(message: "请先配置 API 地址")
            return
        }

        toastManager.showLoading(message: "正在读取文件…")
        Task {
            toastManager.showLoading(message: "正在导入备份…")
            await boxModel.impGlobalBak(bakData: jsonString)
            toastManager.showLoading(message: "导入成功")
            try? await Task.sleep(nanoseconds: 800_000_000)
            toastManager.hideLoading()
        }
    }
}
