//
//  Navigation.swift
//  RelayMac
//
//  Where the window is: the sidebar selection plus the detail column's
//  navigation path. One navigator per window, shared with the menu bar
//  commands (⌘1…⌘4, ⌘[, ⌘K) through `focusedSceneObject`.
//

import SwiftUI

enum SidebarItem: Hashable {
    case favorites
    case allApps
    case runs
    case assistant
    case subscription(String)
    case scripts
    case data
    case backups
    case logs

    var title: String {
        switch self {
        case .favorites: return "收藏"
        case .allApps: return "全部应用"
        case .runs: return "运行记录"
        case .assistant: return "AI 助手"
        case .subscription: return "订阅"
        case .scripts: return "脚本"
        case .data: return "数据"
        case .backups: return "备份"
        case .logs: return "日志"
        }
    }

    /// Tooltip naming the 前往 menu shortcut, where there is one.
    var shortcutHelp: String {
        switch self {
        case .favorites: return "收藏 (⌘1)"
        case .allApps: return "全部应用 (⌘2)"
        case .runs: return "运行记录 (⌘3)"
        case .assistant: return "AI 助手 (⌘4)"
        default: return title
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
        case .subscription: return "link"
        case .scripts: return "curlybraces"
        case .data: return "cylinder.split.1x2"
        case .backups: return "archivebox"
        case .logs: return "doc.text.magnifyingglass"
        }
    }
}

/// Values pushed onto the detail column's `NavigationStack`.
enum MacRoute: Hashable {
    case app(id: String)
    case subscription(url: String)
    case backup(id: String)
    case run(id: UUID)
}

@MainActor
final class MacNavigator: ObservableObject {
    @Published var sidebar: SidebarItem? = .allApps {
        didSet { if oldValue != sidebar { path = [] } }
    }
    @Published var path: [MacRoute] = []
    @Published var showInspector = true
    @Published var showAddSubscription = false
    @Published var showConnection = false

    func go(_ item: SidebarItem) {
        sidebar = item
        path = []
    }

    func open(_ route: MacRoute) {
        path.append(route)
    }

    func back() {
        if !path.isEmpty { path.removeLast() }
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

    /// The app's page in the BoxJS web UI.
    static func webURL(appID: String) -> URL? {
        let base = ApiManager.shared.baseURL
        let id = appID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appID
        return URL(string: "\(base)/#/app/\(id)")
    }
}
