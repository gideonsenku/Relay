//
//  Navigation.swift
//  RelayMac
//
//  Where the window is: the sidebar section plus what is selected in it (the
//  app in the detail panel, the run, the backup). Pages show their detail
//  beside the list instead of pushing, so "back" is a browser-like history of
//  these places (⌘[ / ⌘]). One navigator per window, shared with the menu bar
//  commands and the quick panel.
//

import SwiftUI

enum SidebarItem: Hashable {
    case favorites
    case allApps
    case runs
    case assistant
    /// 定时任务 (local mode).
    case tasks
    case subscription(String)
    case scripts
    case data
    case backups
    case logs

    var title: String {
        switch self {
        case .favorites: return "收藏"
        case .allApps: return "应用"
        case .runs: return "运行记录"
        case .assistant: return "AI 助手"
        case .tasks: return "定时任务"
        case .subscription: return "订阅"
        case .scripts: return "脚本"
        case .data: return "数据"
        case .backups: return "备份"
        case .logs: return "日志"
        }
    }

    /// The list scope of the items that show apps; they share one page.
    var appScope: AppScope? {
        switch self {
        case .favorites: return .favorites
        case .allApps: return .all
        case .subscription(let url): return .subscription(url)
        default: return nil
        }
    }

    var systemImage: String {
        switch self {
        case .favorites: return "star"
        case .allApps: return "square.grid.2x2"
        case .runs: return "waveform.path.ecg"
        case .assistant: return "sparkles"
        case .tasks: return "clock"
        case .subscription: return "link"
        case .scripts: return "curlybraces"
        case .data: return "cylinder.split.1x2"
        case .backups: return "archivebox"
        case .logs: return "doc.text.magnifyingglass"
        }
    }
}

/// Places other code can send the window to.
enum MacRoute: Hashable {
    case app(id: String)
    case subscription(url: String)
    case backup(id: String)
    case run(id: UUID)
    case task(id: UUID)
}

/// What the menus show of the navigator. `Commands` don't follow `@Observable`,
/// so these few fields are mirrored here and published only when they change.
@MainActor
final class NavigatorMenuState: ObservableObject {
    @Published fileprivate(set) var sidebarExpanded: Bool
    @Published fileprivate(set) var canGoBack = false
    @Published fileprivate(set) var canGoForward = false

    init(sidebarExpanded: Bool) {
        self.sidebarExpanded = sidebarExpanded
    }
}

/// `@Observable`, so a view redraws only for the fields it reads: J on a list
/// changes `selectedApp` without touching the sidebar or the window.
@MainActor @Observable
final class MacNavigator {
    /// One entry of the back / forward history.
    struct Place: Equatable {
        var sidebar: SidebarItem
        var app: String?
        var run: UUID?
        var backup: String?
        var task: UUID?
    }

    var sidebar: SidebarItem = .allApps
    /// The app in the apps page's detail panel.
    var selectedApp: String?
    var selectedRun: UUID?
    var selectedBackup: String?
    var selectedTask: UUID?
    /// The full sidebar, or the icon rail (⌃⌘S). Remembered across launches.
    var sidebarExpanded = MacNavigator.storedSidebarExpanded {
        didSet {
            UserDefaults.standard.set(sidebarExpanded, forKey: Self.sidebarExpandedKey)
            if menu.sidebarExpanded != sidebarExpanded { menu.sidebarExpanded = sidebarExpanded }
        }
    }
    var showAddSubscription = false
    var showConnection = false
    private(set) var backStack: [Place] = [] {
        didSet { if menu.canGoBack != canGoBack { menu.canGoBack = canGoBack } }
    }
    private(set) var forwardStack: [Place] = [] {
        didSet { if menu.canGoForward != canGoForward { menu.canGoForward = canGoForward } }
    }
    @ObservationIgnored let menu = NavigatorMenuState(sidebarExpanded: MacNavigator.storedSidebarExpanded)

    private static let sidebarExpandedKey = "RelayMac.sidebarExpanded"
    private static var storedSidebarExpanded: Bool {
        UserDefaults.standard.object(forKey: sidebarExpandedKey) as? Bool ?? true
    }

    var place: Place {
        Place(sidebar: sidebar, app: selectedApp, run: selectedRun, backup: selectedBackup, task: selectedTask)
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func go(_ item: SidebarItem) {
        navigate { $0.sidebar = item }
    }

    func open(_ route: MacRoute) {
        navigate { place in
            switch route {
            case .app(let id):
                if place.sidebar.appScope == nil { place.sidebar = .allApps }
                place.app = id
            case .subscription(let url):
                place.sidebar = .subscription(url)
            case .backup(let id):
                place.sidebar = .backups
                place.backup = id
            case .run(let id):
                place.sidebar = .runs
                place.run = id
            case .task(let id):
                place.sidebar = .tasks
                place.task = id
            }
        }
    }

    func back() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(place)
        apply(previous)
    }

    func forward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(place)
        apply(next)
    }

    private func navigate(_ change: (inout Place) -> Void) {
        var next = place
        change(&next)
        guard next != place else { return }
        backStack.append(place)
        if backStack.count > 60 { backStack.removeFirst() }
        if !forwardStack.isEmpty { forwardStack = [] }
        apply(next)
    }

    /// Only what changed is set, so pages that read one field aren't redrawn for another.
    private func apply(_ place: Place) {
        if sidebar != place.sidebar { sidebar = place.sidebar }
        if selectedApp != place.app { selectedApp = place.app }
        if selectedRun != place.run { selectedRun = place.run }
        if selectedBackup != place.backup { selectedBackup = place.backup }
        if selectedTask != place.task { selectedTask = place.task }
    }
}

// MARK: - Catalog

/// Apps grouped the way the list shows them: one group per subscription in the
/// user's order, then BoxJS's built-in apps.
struct AppGroup: Identifiable {
    let id: String
    let name: String
    let iconURL: URL?
    let author: String
    let updateTime: String
    let url: String?
    let apps: [AppModel]
    /// The subscription could not be read (fetch error or nothing usable in it).
    let isBroken: Bool
    let issueCount: Int
}

@MainActor
final class AppCatalog: ObservableObject {
    @Published private(set) var groups: [AppGroup] = []
    @Published private(set) var appsByID: [String: AppModel] = [:]
    @Published private(set) var groupNameByApp: [String: String] = [:]

    static let builtinID = "builtin"

    func rebuild(from data: BoxDataResp) {
        let caches = data.displayAppSubCaches
        var seenURLs = Set<String>()
        var groups: [AppGroup] = []
        for sub in data.appsubs where seenURLs.insert(sub.url).inserted {
            let cache = caches[sub.url]
            let broken = (sub.isErr ?? false) || cache?.isValid != true
            let apps = broken ? [] : (cache?.apps ?? []).map { data.loadAppBaseInfo($0) }
            groups.append(AppGroup(
                id: sub.url,
                name: cache?.name ?? "匿名订阅",
                iconURL: cache.flatMap { URL(string: $0.icon) },
                author: cache?.author ?? "",
                updateTime: cache?.updateTime ?? "",
                url: sub.url,
                apps: apps,
                isBroken: broken,
                issueCount: cache?.issues.count ?? 0
            ))
        }
        let builtin = data.displaySysApps
        if !builtin.isEmpty {
            groups.append(AppGroup(
                id: Self.builtinID, name: "内置应用", iconURL: nil, author: "BoxJS",
                updateTime: "", url: nil, apps: builtin, isBroken: false, issueCount: 0
            ))
        }

        var byID: [String: AppModel] = [:]
        var groupNames: [String: String] = [:]
        for group in groups {
            for app in group.apps where byID[app.id] == nil {
                byID[app.id] = app
                groupNames[app.id] = group.name
            }
        }
        self.groups = groups
        appsByID = byID
        groupNameByApp = groupNames
    }

    var appCount: Int { appsByID.count }
    var subscriptionCount: Int { groups.filter { $0.id != Self.builtinID }.count }

    func group(url: String) -> AppGroup? {
        groups.first { $0.url == url }
    }
}

// MARK: - App actions shared by the list, the detail page and the menus

@MainActor
enum AppActions {
    static func toggleFavorite(_ ids: [String], boxModel: BoxJsViewModel) -> Bool {
        var favs = boxModel.boxData.usercfgs?.favapps ?? []
        let allFav = ids.allSatisfy(favs.contains)
        if allFav {
            favs.removeAll(where: ids.contains)
        } else {
            for id in ids where !favs.contains(id) { favs.append(id) }
        }
        boxModel.updateData(path: "usercfgs.favapps", data: favs)
        return !allFav
    }

    static func copyIDs(_ ids: [String]) {
        PlatformBridge.copyToPasteboard(ids.joined(separator: "\n"))
    }

    /// The app's page in the BoxJS web UI; none in local mode (no web UI there).
    static func webURL(appID: String) -> URL? {
        guard !ApiManager.shared.isLocal else { return nil }
        let base = ApiManager.shared.baseURL
        let id = appID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appID
        return URL(string: "\(base)/#/app/\(id)")
    }
}
