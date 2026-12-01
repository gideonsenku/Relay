//
//  MainWindowView.swift
//  RelayMac
//
//  The one main window (方向 D): no title bar or toolbar, the sidebar on the
//  window's ground and the page in a white panel beside it. Pages draw their
//  own header row; the menu bar carries every command.
//

import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(MacNavigator.self) var nav

    @Environment(\.openWindow) private var openWindow
    @State private var showOnboarding = false
    @AppStorage(ThemePreference.storageKey) private var theme = ThemePreference.auto.rawValue

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
            panel
        }
        .coordinateSpace(.named(SidebarTips.space))
        .overlay { SidebarTipLayer() }
        .background(RColor.ground)
        .ignoresSafeArea()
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
        .sheet(isPresented: Bindable(nav).showAddSubscription) {
            AddSubscriptionSheet()
                .themedAccent()
                .environmentObject(boxModel)
                .environmentObject(toastManager)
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

    /// The page on a white panel, inset from the window edge.
    private var panel: some View {
        DetailRoot(item: nav.sidebar)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.04), radius: 1.5, y: 1)
            .overlay(alignment: .top) {
                MacToast()
                    .environmentObject(toastManager)
                    .padding(.top, 60)
            }
            .padding([.top, .trailing, .bottom], 8)
    }
}

/// The page for a sidebar item.
struct DetailRoot: View {
    let item: SidebarItem

    var body: some View {
        switch item {
        case .favorites:
            AppsPage(scope: .all, initialFilter: .favorites)
                .id("apps")
        case .allApps:
            AppsPage(scope: .all)
                .id("apps")
        case .subscription(let url):
            AppsPage(scope: .subscription(url))
                .id("apps")
        case .runs:
            RunsPage()
        case .assistant:
            AssistantPage()
        case .tasks:
            TasksPage()
        case .scripts:
            MacScriptEditorView()
        case .data:
            MacDataViewerView()
        case .backups:
            MacBackupView()
        case .logs:
            MacLogViewerView()
        }
    }
}
