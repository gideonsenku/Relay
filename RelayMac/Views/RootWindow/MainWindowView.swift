//
//  MainWindowView.swift
//  RelayMac
//
//  The one main window: a native NavigationSplitView (glass sidebar on macOS
//  26), a NavigationStack in the detail column, and the toolbar each page
//  contributes. Nothing here draws its own chrome.
//

import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var nav: MacNavigator

    @Environment(\.openWindow) private var openWindow
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var showOnboarding = false
    @AppStorage(ThemePreference.storageKey) private var theme = ThemePreference.auto.rawValue

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            NavigationStack(path: $nav.path) {
                DetailRoot(item: nav.sidebar ?? .allApps)
                    // The app lists share one page, so switching between them updates
                    // the table and toolbar in place instead of rebuilding both.
                    .id(nav.sidebar?.appScope == nil ? nav.sidebar : .allApps)
                    .navigationDestination(for: MacRoute.self) { route in
                        MacRouteDestination(route: route)
                    }
            }
        }
        .frame(minWidth: 940, minHeight: 600)
        .themedAccent()
        .preferredColorScheme(ThemePreference(rawValue: theme)?.colorScheme)
        .sheet(isPresented: $showOnboarding) {
            MacOnboardingSheet()
                .themedAccent()
                .environmentObject(apiManager)
                .environmentObject(toastManager)
                .environmentObject(boxModel)
        }
        .sheet(isPresented: $nav.showAddSubscription) {
            AddSubscriptionSheet()
                .themedAccent()
                .environmentObject(boxModel)
                .environmentObject(toastManager)
        }
        .overlay(alignment: .bottom) {
            MacToast()
                .environmentObject(toastManager)
                .padding(.bottom, 20)
        }
        .onAppear {
            showOnboarding = !apiManager.isApiUrlSet()
            AppServices.shared.openMainWindowAction = { [openWindow] in
                openWindow(id: AppServices.mainWindowID)
            }
        }
        .onChange(of: apiManager.isApiUrlSet()) { _, isSet in
            showOnboarding = !isSet
        }
    }
}

/// The root page for a sidebar item.
struct DetailRoot: View {
    let item: SidebarItem

    var body: some View {
        if let scope = item.appScope {
            AppsListView(scope: scope)
        } else {
            page
        }
    }

    @ViewBuilder
    private var page: some View {
        switch item {
        case .favorites, .allApps, .subscription:
            EmptyView()  // shown by `body`
        case .runs:
            RunsView()
        case .assistant:
            AssistantPage()
        case .scripts:
            MacScriptEditorView()
                .padding(20)
                .navigationTitle("脚本")
        case .data:
            MacDataViewerView()
                .padding(20)
                .navigationTitle("数据")
        case .backups:
            MacBackupView()
        case .logs:
            MacLogViewerView()
                .padding(20)
                .navigationTitle("日志")
        }
    }
}
