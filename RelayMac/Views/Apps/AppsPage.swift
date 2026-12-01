//
//  AppsPage.swift
//  RelayMac
//
//  应用 (方向 D): the apps grouped by subscription in a quiet list, with the
//  selected app's detail in a panel on the right instead of a pushed page.
//  Filter chips and search in the header; a checkbox on each row (⌘-click,
//  ⇧-click, X) gathers apps for 依次运行 in the floating bar. ↑↓ or J/K move,
//  F favorites, esc clears the checks and then closes the panel; ⌘↩ runs
//  through the 应用 menu, which reads `appCommands`.
//

import AppKit
import SwiftUI

enum AppScope: Hashable {
    case all
    case favorites
    case subscription(String)
}

/// The header's filter chips.
enum AppFilter: String, CaseIterable, Identifiable {
    case all, favorites, failed, sessions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .failed: return "失败"
        case .sessions: return "有会话"
        }
    }
}

private enum AppSort: Hashable {
    case source, name, lastRun, sessions
}

struct AppRow: Identifiable {
    /// Unique per row even if two groups list the same app id.
    let id: String
    let app: AppModel
    let groupName: String
    var sessionCount = 0
    var lastRun: RunRecord?
    var isFavorite = false
    /// Waiting its turn in a batch run.
    var isQueued = false
}

struct AppsPage: View {
    let scope: AppScope
    var initialFilter: AppFilter = .all

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var catalog: AppCatalog
    @Environment(MacNavigator.self) var nav
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accentPalette) private var palette

    @StateObject private var panel = AppPanelState()
    @State private var query = ""
    @State private var filter: AppFilter = .all
    @State private var sort: AppSort = .source
    @State private var checked = Set<String>()
    @State private var anchor: String?
    @State private var pendingClear: [AppModel] = []
    @State private var confirmDeleteSubscription = false
    @State private var width: CGFloat = 1000
    @FocusState private var listFocused: Bool
    @AppStorage("RelayMac.collapsedGroups") private var collapsedRaw = ""
    @AppStorage(KeyboardPreferences.singleKeyShortcutsKey) private var singleKeys = true

    var body: some View {
        let data = makeData()
        VStack(spacing: 0) {
            header(data)
            if let group = subscriptionGroup, group.isBroken {
                brokenBanner(group)
            }
            HStack(spacing: 0) {
                list(data)
                    .frame(maxWidth: .infinity)
                    // Takes its new width at once while the panel slides: an animated width
                    // would lay out every visible row again on each frame.
                    .transaction(value: selectedApp?.id == nil) { $0.animation = nil }
                if let app = selectedApp {
                    AppDetailPanel(app: app, state: panel, close: closePanel)
                        .id(app.id)
                        .frame(width: panelWidth)
                        .overlay(alignment: .leading) { RColor.line2.frame(width: 1) }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.18), value: selectedApp?.id == nil)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .rootFocusedSceneValue(\.appCommands, commandContext(data))
        .onAppear {
            if filter != initialFilter { filter = initialFilter }
            listFocused = true
        }
        .onChange(of: initialFilter) { filter = initialFilter }
        // 应用 and the subscriptions share this page; each starts with a clean list.
        .onChange(of: scope) {
            query = ""
            filter = initialFilter
            sort = .source
            checked = []
        }
        .confirmationDialog(
            "删除订阅「\(subscriptionGroup?.name ?? "")」？",
            isPresented: $confirmDeleteSubscription,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive, action: deleteSubscription)
        } message: {
            Text("订阅里的应用会从列表中移除，已保存的数据和会话不受影响。")
        }
        .confirmationDialog(
            clearTitle,
            isPresented: Binding(get: { !pendingClear.isEmpty }, set: { if !$0 { pendingClear = [] } }),
            titleVisibility: .visible
        ) {
            Button("清除", role: .destructive) { clearData(pendingClear) }
        } message: {
            Text("会把这些键写成空值。删掉的数据无法恢复，可以先在应用里保存为会话。")
        }
    }

    // MARK: - Header

    private func header(_ data: ListData) -> some View {
        RPageHeader(title: title, meta: meta(data)) {
            HStack(spacing: 2) {
                ForEach(AppFilter.allCases) { item in
                    RChip(title: item.title, count: data.counts[item] ?? 0, isOn: filter == item) {
                        filter = item
                    }
                }
            }
            .padding(.leading, 4)
            Spacer(minLength: 8)
            Button(action: reload) {
                Label("重新载入", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.rIcon)
            .help("从 BoxJS 重新载入 (⌘R)")
            moreMenu
            RSearchField(prompt: "筛选应用", text: $query, width: min(220, max(150, width * 0.16)))
        }
    }

    private var moreMenu: some View {
        Menu {
            Picker("排序方式", selection: $sort) {
                Text("订阅顺序").tag(AppSort.source)
                Text("名称").tag(AppSort.name)
                Text("上次运行").tag(AppSort.lastRun)
                Text("会话数").tag(AppSort.sessions)
            }
            .pickerStyle(.inline)
            Divider()
            Button("添加订阅…") { nav.showAddSubscription = true }
            Button("从订阅地址刷新全部订阅", action: refreshAllSubscriptions)
            if let group = subscriptionGroup {
                Divider()
                Button("刷新这个订阅") { retry(group) }
                Button("拷贝订阅链接") {
                    PlatformBridge.copyToPasteboard(group.url ?? "")
                    toastManager.showToast(message: "已拷贝订阅链接")
                }
                if let repo = boxModel.boxData.appSubCaches[group.url ?? ""]?.repo.nilIfEmpty, let url = URL(string: repo) {
                    Button("打开订阅主页") { PlatformBridge.open(url) }
                }
                Divider()
                Button("删除订阅…", role: .destructive) { confirmDeleteSubscription = true }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.rIcon)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("排序和订阅操作")
    }

    private func brokenBanner(_ group: AppGroup) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
            Text("这个订阅上次更新失败，BoxJS 没能读取它的内容。")
            Spacer(minLength: 8)
            Button("重新更新") { retry(group) }
                .buttonStyle(.rSecondary)
        }
        .font(RFont.small)
        .foregroundStyle(RColor.warn)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RColor.warnSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    // MARK: - List

    @ViewBuilder
    private func list(_ data: ListData) -> some View {
        if data.isEmpty {
            emptyState
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let compact = listWidth < 520
            let multi = !checked.isEmpty
            let isDark = IconDarkness.isDark(colorScheme: colorScheme)
            let selectedID = nav.selectedApp
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(data.sections) { section in
                            if let group = section.header {
                                AppGroupHeader(group: group, count: section.matched, collapsed: section.collapsed,
                                               canCollapse: !data.isFiltering) {
                                    toggleGroup(section.id)
                                } retry: {
                                    retry(group)
                                }
                            }
                            ForEach(section.rows) { row in
                                AppListRow(
                                    row: row,
                                    selected: row.app.id == selectedID,
                                    checked: checked.contains(row.app.id),
                                    multi: multi,
                                    compact: compact,
                                    isDark: isDark,
                                    tap: { tap(row, in: data) },
                                    check: { toggleCheck(row.app.id) },
                                    run: { AppServices.shared.run([row.app]) },
                                    favorite: { toggleFavorite([row.app]) }
                                )
                                .id(row.id)
                                .contextMenu {
                                    AppContextMenu(apps: contextApps(row, in: data), clearData: { pendingClear = $0 })
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 96)
                }
                .onChange(of: nav.selectedApp) { _, id in
                    guard let id, let row = data.rows.first(where: { $0.app.id == id }) else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(row.id) }
                }
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                moveSelection(by: press.key == .downArrow ? 1 : -1, in: data)
                return .handled
            }
            .onKeyPress(.escape) {
                if !checked.isEmpty {
                    checked = []
                    return .handled
                }
                if nav.selectedApp != nil {
                    closePanel()
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "jkfxJKFX "), phases: [.down, .repeat]) { press in
                guard press.modifiers.subtracting(.capsLock).isEmpty, singleKeys else { return .ignored }
                switch press.characters.lowercased() {
                case "j": moveSelection(by: 1, in: data)
                case "k": moveSelection(by: -1, in: data)
                case "x", " ":
                    guard press.phase == .down, let id = nav.selectedApp else { return .handled }
                    toggleCheck(id)
                default:
                    guard press.phase == .down else { return .handled }
                    toggleFavorite(commandApps(in: data))
                }
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "aA")) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                checked = Set(data.rows.map(\.app.id))
                return .handled
            }
            .overlay(alignment: .bottom) {
                if multi {
                    batchBar(data)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.15), value: multi)
        }
    }

    private func batchBar(_ data: ListData) -> some View {
        let apps = data.rows.map(\.app).filter { checked.contains($0.id) }
        var seen = Set<String>()
        let unique = apps.filter { seen.insert($0.id).inserted }
        return RFloatingBar {
            Text("已选 \(unique.count) 个")
                .font(RFont.smallMedium)
                .foregroundStyle(RColor.text)
                .padding(.trailing, 8)
            Button {
                AppServices.shared.run(unique)
                checked = []
            } label: {
                Label("依次运行", systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.rPrimary)
            .help("一个接一个运行 (⌘↩)")
            Button("收藏") {
                let ids = unique.map(\.id)
                let favs = boxModel.boxData.usercfgs?.favapps ?? []
                if !ids.allSatisfy(favs.contains) { _ = AppActions.toggleFavorite(ids.filter { !favs.contains($0) }, boxModel: boxModel) }
                toastManager.showToast(message: "已收藏 \(ids.count) 个应用")
                checked = []
            }
            .buttonStyle(.rGhost)
            Button("全选") { checked = Set(data.rows.map(\.app.id)) }
                .buttonStyle(.rGhost)
                .help("全选 (⌘A)")
            Button {
                checked = []
            } label: {
                Label("取消选择", systemImage: "xmark")
            }
            .buttonStyle(.rIcon)
            .help("取消选择 (esc)")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !query.isEmpty {
            REmptyState(systemImage: "magnifyingglass", title: "没有找到「\(query)」", message: "换个关键词，或者清空筛选。")
        } else if filter != .all {
            switch filter {
            case .favorites:
                REmptyState(systemImage: "star", title: "还没有收藏的应用", message: "选中一个应用按 F 或 ⌘D 收藏，收藏的应用可以用 ⇧⌘↩ 一次运行。")
            case .failed:
                REmptyState(systemImage: "checkmark.circle", title: "今天没有失败的脚本", message: "这里只统计在 Relay 里运行的脚本。")
            case .sessions:
                REmptyState(systemImage: "person.2", title: "没有保存过会话的应用", message: "在应用详情的会话里，可以把当前数据保存为会话。")
            case .all:
                EmptyView()
            }
        } else if case .subscription = scope {
            REmptyState(systemImage: "exclamationmark.triangle", title: "这个订阅里没有应用", message: "BoxJS 没能读取它，或者它是空的。检查订阅链接后重新更新。") {
                if let group = subscriptionGroup {
                    Button("重新更新") { retry(group) }.buttonStyle(.rSecondary)
                }
            }
        } else if boxModel.isDataLoaded {
            REmptyState(systemImage: "square.grid.2x2", title: "还没有应用", message: "添加一个订阅，订阅里的应用会出现在这里。") {
                Button("添加订阅…") { nav.showAddSubscription = true }.buttonStyle(.rPrimary)
            }
        } else {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在载入 BoxJS…").font(RFont.small).foregroundStyle(RColor.text2)
            }
        }
    }

    // MARK: - Data

    private struct ListSection: Identifiable {
        let id: String
        let header: AppGroup?
        let rows: [AppRow]
        let matched: Int
        let collapsed: Bool
    }

    private struct ListData {
        var sections: [ListSection] = []
        var counts: [AppFilter: Int] = [:]
        var total = 0
        var isFiltering = false

        var rows: [AppRow] { sections.flatMap(\.rows) }
        var isEmpty: Bool { sections.allSatisfy { $0.rows.isEmpty } && sections.allSatisfy { $0.header == nil || !$0.collapsed } }
    }

    private func makeData() -> ListData {
        let favorites = Set(boxModel.boxData.usercfgs?.favapps ?? [])
        let sessionCounts = Dictionary(grouping: boxModel.boxData.sessions, by: \.appId).mapValues(\.count)
        var lastRuns: [String: RunRecord] = [:]
        for record in runs.records {
            if let appId = record.appId, lastRuns[appId] == nil { lastRuns[appId] = record }
        }
        let failing = Set(runs.unresolvedFailuresToday.compactMap(\.appId))

        func row(_ app: AppModel, id: String, group: String) -> AppRow {
            AppRow(id: id, app: app, groupName: group,
                   sessionCount: sessionCounts[app.id] ?? 0,
                   lastRun: lastRuns[app.id],
                   isFavorite: favorites.contains(app.id),
                   isQueued: runs.queuedAppIDs.contains(app.id))
        }

        var base: [(id: String, header: AppGroup?, rows: [AppRow])] = []
        switch scope {
        case .all, .favorites:
            base = catalog.groups.map { group in
                (group.id, group, group.apps.map { row($0, id: "\(group.id)\u{1}\($0.id)", group: group.name) })
            }
        case .subscription(let url):
            if let group = catalog.group(url: url) {
                base = [(url, nil, group.apps.map { row($0, id: $0.id, group: group.name) })]
            }
        }

        var data = ListData()
        let everything = base.flatMap(\.rows)
        data.total = Set(everything.map(\.app.id)).count
        func passesFilter(_ row: AppRow, _ filter: AppFilter) -> Bool {
            switch filter {
            case .all: return true
            case .favorites: return row.isFavorite
            case .failed: return failing.contains(row.app.id)
            case .sessions: return row.sessionCount > 0
            }
        }
        for item in AppFilter.allCases {
            data.counts[item] = Set(everything.filter { passesFilter($0, item) }.map(\.app.id)).count
        }

        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        data.isFiltering = !needle.isEmpty || filter != .all
        func passes(_ row: AppRow) -> Bool {
            guard passesFilter(row, filter) else { return false }
            guard !needle.isEmpty else { return true }
            let app = row.app
            return app.name.lowercased().contains(needle)
                || app.id.lowercased().contains(needle)
                || app.author.lowercased().contains(needle)
                || AppText.summary(of: app).lowercased().contains(needle)
        }

        let collapsed = collapsedGroups
        data.sections = base.compactMap { entry in
            var rows = entry.rows.filter(passes)
            switch sort {
            case .source: break
            case .name: rows.sort { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
            case .lastRun: rows.sort { ($0.lastRun?.startedAt ?? .distantPast) > ($1.lastRun?.startedAt ?? .distantPast) }
            case .sessions: rows.sort { $0.sessionCount > $1.sessionCount }
            }
            if rows.isEmpty && (data.isFiltering || entry.header == nil || !(entry.header?.isBroken ?? false)) { return nil }
            let isCollapsed = !data.isFiltering && entry.header != nil && collapsed.contains(entry.id)
            return ListSection(id: entry.id, header: entry.header, rows: isCollapsed ? [] : rows,
                               matched: rows.count, collapsed: isCollapsed)
        }
        return data
    }

    private var selectedApp: AppModel? {
        nav.selectedApp.flatMap { catalog.appsByID[$0] }
    }

    private var listWidth: CGFloat {
        width - (selectedApp == nil ? 0 : panelWidth)
    }

    private var panelWidth: CGFloat {
        min(540, max(420, width * 0.46))
    }

    private var collapsedGroups: Set<String> {
        Set(collapsedRaw.split(separator: "\n").map(String.init))
    }

    private var subscriptionURL: String? {
        if case .subscription(let url) = scope { return url }
        return nil
    }

    private var subscriptionGroup: AppGroup? {
        subscriptionURL.flatMap { catalog.group(url: $0) }
    }

    private var title: String {
        subscriptionGroup?.name ?? (subscriptionURL == nil ? "全部应用" : "订阅")
    }

    private func meta(_ data: ListData) -> String {
        if let group = subscriptionGroup {
            return ([group.author] + [AppGroupHeader.updatedText(group.updateTime)].compactMap { $0 })
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return "\(data.total) 个"
    }

    private var clearTitle: String {
        pendingClear.count == 1 ? "清除「\(pendingClear[0].name)」的全部数据？" : "清除 \(pendingClear.count) 个应用的全部数据？"
    }

    /// Checked apps when there are any, else the selected one.
    private func commandApps(in data: ListData) -> [AppModel] {
        if !checked.isEmpty {
            var seen = Set<String>()
            return data.rows.map(\.app).filter { checked.contains($0.id) && seen.insert($0.id).inserted }
        }
        return selectedApp.map { [$0] } ?? []
    }

    private func contextApps(_ row: AppRow, in data: ListData) -> [AppModel] {
        checked.contains(row.app.id) ? commandApps(in: data) : [row.app]
    }

    private func commandContext(_ data: ListData) -> AppCommandContext {
        let apps = commandApps(in: data)
        return AppCommandContext(
            apps: apps,
            open: nil,
            manageSessions: selectedApp == nil ? nil : { [panel] in panel.tab = .sessions },
            clearData: apps.count == 1 && !(apps[0].keys ?? []).isEmpty ? { pendingClear = apps } : nil
        )
    }

    // MARK: - Actions

    private func tap(_ row: AppRow, in data: ListData) {
        listFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            toggleCheck(row.app.id)
        } else if flags.contains(.shift), let anchor {
            let ids = data.rows.map(\.app.id)
            if let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: row.app.id) {
                checked.formUnion(ids[min(a, b)...max(a, b)])
            }
        } else {
            nav.selectedApp = row.app.id
            anchor = row.app.id
        }
    }

    private func toggleCheck(_ id: String) {
        if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
        anchor = id
    }

    private func closePanel() {
        nav.selectedApp = nil
        listFocused = true
    }

    private func moveSelection(by delta: Int, in data: ListData) {
        let ids = data.rows.map(\.app.id)
        guard !ids.isEmpty else { return }
        let current = nav.selectedApp.flatMap { ids.firstIndex(of: $0) }
        let next = current.map { min(max($0 + delta, 0), ids.count - 1) } ?? (delta > 0 ? 0 : ids.count - 1)
        nav.selectedApp = ids[next]
        anchor = ids[next]
    }

    private func toggleFavorite(_ apps: [AppModel]) {
        guard !apps.isEmpty else { return }
        let added = AppActions.toggleFavorite(apps.map(\.id), boxModel: boxModel)
        let what = apps.count == 1 ? "「\(apps[0].name)」" : "\(apps.count) 个应用"
        toastManager.showToast(message: (added ? "已收藏" : "已取消收藏") + what)
    }

    private func toggleGroup(_ id: String) {
        var groups = collapsedGroups
        if groups.contains(id) { groups.remove(id) } else { groups.insert(id) }
        collapsedRaw = groups.sorted().joined(separator: "\n")
    }

    private func reload() {
        Task { @MainActor in
            await boxModel.fetchDataAsync()
            toastManager.showToast(message: "已从 BoxJS 重新载入")
        }
    }

    private func refreshAllSubscriptions() {
        toastManager.showLoading(message: "正在刷新全部订阅…")
        Task { @MainActor in
            let result = await boxModel.reloadAllAppSub()
            toastManager.hideLoading()
            toastManager.showToast(message: result == .refreshed ? "已刷新全部订阅" : "部分订阅没能刷新")
        }
    }

    private func retry(_ group: AppGroup) {
        guard let url = group.url else { return }
        toastManager.showLoading(message: "正在重新获取「\(group.name)」…")
        Task { @MainActor in
            let result = await boxModel.reloadAppSub(url: url)
            toastManager.hideLoading()
            toastManager.showToast(message: result == .refreshed ? "「\(group.name)」已刷新" : "「\(group.name)」没能刷新")
        }
    }

    private func clearData(_ apps: [AppModel]) {
        for app in apps { boxModel.clearAppDatas(app: app) }
        toastManager.showToast(message: apps.count == 1 ? "已清除「\(apps[0].name)」的数据" : "已清除 \(apps.count) 个应用的数据")
        pendingClear = []
    }

    private func deleteSubscription() {
        guard let url = subscriptionURL else { return }
        nav.go(.allApps)
        Task { await boxModel.deleteAppSub(url: url) }
        toastManager.showToast(message: "已删除订阅")
    }
}

// MARK: - Row

/// One app: checkbox, icon, name and description, last run, and the run / favorite buttons on hover.
private struct AppListRow: View {
    let row: AppRow
    let selected: Bool
    let checked: Bool
    let multi: Bool
    let compact: Bool
    let isDark: Bool
    let tap: () -> Void
    let check: () -> Void
    let run: () -> Void
    let favorite: () -> Void

    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        let app = row.app
        HStack(spacing: 12) {
            checkbox
            AppIconView(app: app, size: 30, isDark: isDark)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(RColor.text)
                        .lineLimit(1)
                    if row.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(RColor.star)
                            .accessibilityLabel("已收藏")
                    }
                }
                Text(subtitle)
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            status
            HStack(spacing: 2) {
                Button(action: run) {
                    Label("运行", systemImage: "play.fill")
                }
                .buttonStyle(.rIcon)
                .disabled(isBusy || RunHistory.primaryScript(of: app) == nil)
                .help(isBusy ? "正在运行…" : "运行 (⌘↩)")
                Button(action: favorite) {
                    Label(row.isFavorite ? "取消收藏" : "收藏", systemImage: row.isFavorite ? "star.slash" : "star")
                }
                .buttonStyle(.rIcon)
                .help(row.isFavorite ? "取消收藏 (F)" : "收藏 (F)")
            }
            .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .onHover { hovering = $0 }
        .help(app.author.asHandle)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "打开", tap)
    }

    private var background: Color {
        if selected { return RSelectionTint.fill(palette, dark: colorScheme == .dark) }
        if checked || hovering { return RColor.hover }
        return .clear
    }

    private var checkbox: some View {
        Button(action: check) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(checked ? palette.fill : .clear)
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(checked ? palette.fill : RColor.off, lineWidth: 1.5)
                }
                .overlay {
                    if checked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .heavy))
                            .foregroundStyle(palette.onFill)
                    }
                }
                .frame(width: 16, height: 16)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .opacity(checked || multi || hovering ? 1 : 0)
        .accessibilityLabel("选择 \(row.app.name)")
        .accessibilityValue(checked ? "已选" : "未选")
        .help("选择 (⌘-点按 或 X)")
    }

    private var subtitle: String {
        let summary = AppText.summary(of: row.app)
        return summary.isEmpty ? row.app.author.asHandle : summary
    }

    private var isBusy: Bool {
        row.isQueued || row.lastRun?.isRunning == true
    }

    @ViewBuilder
    private var status: some View {
        let state = RunState(record: row.lastRun, queued: row.isQueued, runnable: RunHistory.primaryScript(of: row.app) != nil)
        if compact {
            state.indicator(palette: palette)
                .frame(width: 14)
                .help(state.help)
        } else {
            HStack(spacing: 7) {
                state.indicator(palette: palette)
                Text(state.text)
                    .font(RFont.small)
                    .foregroundStyle(state.textColor(palette: palette))
                    .lineLimit(1)
            }
            .frame(width: 118, alignment: .leading)
            .help(state.help)
            Text(state.time ?? "")
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }
}

/// The last-run state as the list, the panel and the quick panel show it.
struct RunState {
    let record: RunRecord?
    var queued = false
    var runnable = true

    var isRunning: Bool { !queued && record?.isRunning == true }

    var text: String {
        if queued { return "等待运行…" }
        guard let record else { return runnable ? "还没运行过" : "没有脚本" }
        if record.isRunning { return "运行中…" }
        return record.failed ? (record.failureSummary.map { Self.short($0) } ?? "失败") : "成功"
    }

    var time: String? {
        guard !queued, let record, !record.isRunning else { return nil }
        return record.shortTime
    }

    var help: String {
        if queued { return "排在前面的脚本运行完后开始" }
        guard let record else { return runnable ? "还没有在 Relay 里运行过" : "这个应用没有脚本" }
        if let failure = record.failureSummary { return failure }
        return "\(record.startedAt.relayDateTime) · \(record.resultText) · \(record.durationText)"
    }

    func textColor(palette: AccentPalette) -> Color {
        if queued || record == nil { return RColor.text2 }
        if record?.isRunning == true { return palette.text }
        return record?.failed == true ? RColor.err : RColor.text
    }

    @ViewBuilder
    func indicator(palette: AccentPalette) -> some View {
        if isRunning {
            ProgressView().controlSize(.mini).frame(width: 12, height: 12)
        } else {
            RDot(color: dotColor(palette: palette))
        }
    }

    func dotColor(palette: AccentPalette) -> Color {
        if queued { return palette.fill.opacity(0.5) }
        guard let record else { return RColor.off }
        if record.isRunning { return palette.fill }
        return record.failed ? RColor.errDot : RColor.okDot
    }

    /// "请求超时" from "Error: 请求超时（15000 ms） at …".
    private static func short(_ text: String) -> String {
        let trimmed = text.replacingOccurrences(of: "^(Error|错误)[:：]\\s*", with: "", options: .regularExpression)
        return trimmed.count > 14 ? String(trimmed.prefix(14)) + "…" : trimmed
    }
}

// MARK: - Group header

struct AppGroupHeader: View {
    let group: AppGroup
    let count: Int
    let collapsed: Bool
    let canCollapse: Bool
    let toggle: () -> Void
    let retry: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(RColor.text2)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                    Text(group.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(RColor.text)
                        .lineLimit(1)
                    Text("\(count)")
                        .font(RFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(RColor.text2)
                }
                .padding(.leading, 4)
                .padding(.trailing, 6)
                .frame(height: 28)
                .background(hovering && canCollapse ? RColor.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canCollapse)
            .onHover { hovering = $0 }
            .accessibilityLabel(collapsed ? "展开\(group.name)" : "收起\(group.name)")

            if group.isBroken {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle")
                    Text("更新失败")
                }
                .font(RFont.caption)
                .foregroundStyle(RColor.warn)
                if group.url != nil {
                    Button("重试", action: retry)
                        .buttonStyle(RButtonStyle(kind: .ghost, height: 22))
                }
            }
            Spacer(minLength: 8)
            Text(meta)
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
                .lineLimit(1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: 34)
        .padding(.top, 8)
    }

    private var meta: String {
        [group.author, Self.updatedText(group.updateTime)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoPlain = ISO8601DateFormatter()

    /// "3 小时前更新", "昨天更新", "11月25日更新".
    static func updatedText(_ raw: String) -> String? {
        guard !raw.isEmpty, let date = isoFractional.date(from: raw) ?? isoPlain.date(from: raw) else { return nil }
        let calendar = Calendar.current
        let now = Date()
        if calendar.isDateInToday(date) {
            let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
            if minutes < 1 { return "刚刚更新" }
            if minutes < 60 { return "\(minutes) 分钟前更新" }
            return "\(minutes / 60) 小时前更新"
        }
        if calendar.isDateInYesterday(date) { return "昨天更新" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days > 0, days < 7 { return "\(days) 天前更新" }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let style = sameYear ? Date.FormatStyle().month(.defaultDigits).day() : Date.FormatStyle().year().month(.defaultDigits).day()
        return date.formatted(style.locale(.relay)) + "更新"
    }
}

// MARK: - Shared pieces

enum AppText {
    /// Plain text from an app's description fields (`desc`, `descs`, `desc_html`, `descs_html`).
    static func summary(of app: AppModel) -> String {
        if let desc = app.desc?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            return desc.replacingOccurrences(of: "\n", with: " ")
        }
        if let first = app.descs?.first(where: { !$0.isEmpty }) { return first }
        if let html = app.desc_html ?? app.descs_html?.first {
            return html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }
}

/// A centred empty state: a soft icon, a title, a line of help and an optional action.
struct REmptyState<Actions: View>: View {
    let systemImage: String
    let title: String
    var message: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(RColor.text2)
                .frame(width: 44, height: 44)
                .background(RColor.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.bottom, 4)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(RColor.text)
            if let message {
                Text(message)
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            actions
                .padding(.top, 6)
        }
        .padding(24)
    }
}

extension REmptyState where Actions == EmptyView {
    init(systemImage: String, title: String, message: String? = nil) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Context menu

struct AppContextMenu: View {
    let apps: [AppModel]
    var clearData: (([AppModel]) -> Void)?

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager

    var body: some View {
        if let first = apps.first {
            if apps.count == 1 {
                Button("打开") { AppServices.shared.nav.open(.app(id: first.id)) }
            }
            Button(apps.count > 1 ? "依次运行 \(apps.count) 个应用" : "运行") {
                AppServices.shared.run(apps)
            }
            .keyboardShortcut(.return)
            .disabled(!apps.contains { RunHistory.primaryScript(of: $0) != nil })
            Divider()
            Button(isFavorite ? "取消收藏" : "收藏") {
                _ = AppActions.toggleFavorite(apps.map(\.id), boxModel: boxModel)
            }
            .keyboardShortcut("d")
            Button(apps.count > 1 ? "拷贝 \(apps.count) 个应用 ID" : "拷贝应用 ID") {
                AppActions.copyIDs(apps.map(\.id))
                toastManager.showToast(message: apps.count > 1 ? "已拷贝 \(apps.count) 个应用 ID" : "已拷贝应用 ID：\(first.id)")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            if apps.count == 1, let url = AppActions.webURL(appID: first.id) {
                Button("在网页端打开") { PlatformBridge.open(url) }
                    .keyboardShortcut("o", modifiers: [.command, .option])
            }
            if let clearData {
                Divider()
                Button(apps.count > 1 ? "清除 \(apps.count) 个应用的数据…" : "清除应用数据…", role: .destructive) {
                    clearData(apps)
                }
            }
        }
    }

    private var isFavorite: Bool {
        let favs = boxModel.boxData.usercfgs?.favapps ?? []
        return apps.allSatisfy { favs.contains($0.id) }
    }
}
