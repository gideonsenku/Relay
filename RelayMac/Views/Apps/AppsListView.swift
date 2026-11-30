//
//  AppsListView.swift
//  RelayMac
//
//  收藏 / 全部应用 / one subscription: a native Table with collapsible
//  subscription sections, sortable columns and multiple selection. The toolbar
//  carries the filter (全部 / 收藏 / 有会话 / 今天失败), reload, sort, add
//  subscription and search; a status bar sums up the list. ↑↓ (or J/K) move,
//  ↩ or double-click opens, space quick-looks, F or ⌘D favorites, ⌘↩ runs —
//  the menu bar carries the same commands through `appCommands`, and the
//  single-key ones follow Settings › 键盘.
//

import SwiftUI

enum AppScope: Hashable {
    case all
    case favorites
    case subscription(String)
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

    // Sort keys for the column headers.
    var name: String { app.name }
    var lastRunDate: Date { lastRun?.startedAt ?? .distantPast }
}

/// The segmented filter in the toolbar.
enum AppFilter: String, CaseIterable, Identifiable {
    case all, favorites, sessions, failedToday

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .sessions: return "有会话"
        case .failedToday: return "今天失败"
        }
    }
}

/// The toolbar's sort menu, kept in step with the Table's column headers.
private enum AppSort: Hashable {
    case source, name, lastRun, sessions
}

struct AppsListView: View {
    let scope: AppScope

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var catalog: AppCatalog
    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var selection = Set<AppRow.ID>()
    @State private var query = ""
    @State private var filter: AppFilter = .all
    @State private var sortOrder: [KeyPathComparator<AppRow>] = []
    @State private var quickLookRow: AppRow.ID?
    @State private var pendingClear: [AppModel] = []
    @State private var confirmDeleteSubscription = false
    @State private var status: String?
    @State private var statusTask: Task<Void, Never>?
    @AppStorage("RelayMac.collapsedGroups") private var collapsedRaw = ""
    @AppStorage(KeyboardPreferences.singleKeyShortcutsKey) private var singleKeys = true

    var body: some View {
        let data = makeData()
        content(data)
            .navigationTitle(title)
            .navigationSubtitle(subtitle(data))
            .searchable(text: $query, placement: .toolbar, prompt: "搜索")
            .toolbar { toolbar(data) }
            .rootFocusedSceneValue(\.appCommands, commandContext(data))
            // 收藏, 全部应用 and the subscriptions share this view; each starts fresh.
            .onChange(of: scope) {
                selection = []
                query = ""
                filter = .all
                sortOrder = []
                quickLookRow = nil
                status = nil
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

    // MARK: - Content

    @ViewBuilder
    private func content(_ data: ListData) -> some View {
        if data.isEmpty {
            emptyState
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) { statusBar(data) }
        } else {
            table(data)
                .safeAreaInset(edge: .bottom, spacing: 0) { statusBar(data) }
        }
    }

    private func table(_ data: ListData) -> some View {
        Table(of: AppRow.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("应用", value: \AppRow.name) { row in
                AppNameCell(
                    app: row.app,
                    detail: scope == .favorites ? row.groupName : nil,
                    isDark: iconDark
                )
                .popover(isPresented: quickLookBinding(row.id), arrowEdge: .bottom) {
                    AppQuickLookView(app: row.app, groupName: row.groupName, sessionCount: row.sessionCount) {
                        quickLookRow = nil
                        nav.open(.app(id: row.app.id))
                    }
                    .themedAccent()
                    .environmentObject(boxModel)
                }
            }
            .width(min: 200, ideal: 268, max: 380)

            TableColumn("说明") { row in
                DescriptionCell(app: row.app)
            }
            .width(min: 140, ideal: 380)

            TableColumn("会话", value: \AppRow.sessionCount) { row in
                SessionCountCell(count: row.sessionCount)
            }
            .width(min: 48, ideal: 56, max: 76)

            TableColumn("上次运行", value: \AppRow.lastRunDate) { row in
                RunStatusCell(record: row.lastRun, runnable: RunHistory.primaryScript(of: row.app) != nil, queued: row.isQueued)
            }
            .width(min: 130, ideal: 168, max: 220)

            TableColumn("") { row in
                FavoriteCell(isFavorite: row.isFavorite)
            }
            .width(24)
        } rows: {
            ForEach(data.sections) { section in
                if let header = section.header {
                    Section {
                        ForEach(section.rows) { row in
                            TableRow(row)
                        }
                    } header: {
                        GroupHeader(
                            group: header,
                            count: section.matched,
                            collapsed: section.collapsed,
                            canCollapse: !data.isFiltering,
                            toggle: { toggleGroup(section.id) },
                            retry: { retry(header) }
                        )
                    }
                } else {
                    ForEach(section.rows) { row in
                        TableRow(row)
                    }
                }
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .accentTableSelection()
        .contextMenu(forSelectionType: AppRow.ID.self) { ids in
            AppContextMenu(
                apps: apps(for: ids, in: data),
                quickLook: { app in quickLookRow = data.rows.first { ids.contains($0.id) && $0.app.id == app.id }?.id },
                clearData: { pendingClear = $0 }
            )
        } primaryAction: { ids in
            if let app = apps(for: ids, in: data).first { nav.open(.app(id: app.id)) }
        }
        // The popover doesn't take focus, so esc reaches the table: close quick look here.
        .onKeyPress(.escape) {
            guard quickLookRow != nil else { return .ignored }
            quickLookRow = nil
            return .handled
        }
        // Single-key shortcuts (Settings › 键盘 can turn them off); the menu bar has ⌘Y and ⌘D too.
        .onKeyPress(.space) {
            guard singleKeys else { return .ignored }
            if quickLookRow != nil {
                quickLookRow = nil
            } else if let row = data.rows.first(where: { selection.contains($0.id) }) {
                quickLookRow = row.id
            } else {
                return .ignored
            }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "jkfJKF"), phases: [.down, .repeat]) { press in
            guard press.modifiers.subtracting(.capsLock).isEmpty, singleKeys else { return .ignored }
            switch press.characters.lowercased() {
            case "j": moveSelection(by: 1, in: data)
            case "k": moveSelection(by: -1, in: data)
            default:
                guard press.phase == .down else { return .handled }
                toggleFavorite(apps(for: selection, in: data))
            }
            return .handled
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if filter != .all {
            switch filter {
            case .favorites:
                ContentUnavailableView("没有收藏的应用", systemImage: "star", description: Text("选中一个应用，按 ⌘D 收藏。"))
            case .sessions:
                ContentUnavailableView("没有保存过会话的应用", systemImage: "person.2", description: Text("在应用页的会话标签里可以把当前数据保存为会话。"))
            case .failedToday:
                ContentUnavailableView("今天没有失败的脚本", systemImage: "checkmark.circle", description: Text("这里只统计在 Relay 里运行的脚本。"))
            case .all:
                EmptyView()
            }
        } else {
            switch scope {
            case .favorites:
                ContentUnavailableView {
                    Label("还没有收藏", systemImage: "star")
                } description: {
                    Text("在全部应用里选中一个应用，按 ⌘D 收藏。收藏的应用可以用 ⇧⌘↩ 一次全部运行。")
                } actions: {
                    Button("查看全部应用") { nav.go(.allApps) }
                }
            case .all:
                if boxModel.isDataLoaded {
                    ContentUnavailableView {
                        Label("没有应用", systemImage: "square.grid.2x2")
                    } description: {
                        Text("添加一个订阅，订阅里的应用会出现在这里。")
                    } actions: {
                        Button("添加订阅…") { nav.showAddSubscription = true }
                            .prominentAccentButton()
                    }
                } else {
                    ProgressView("正在载入 BoxJS…")
                }
            case .subscription:
                ContentUnavailableView {
                    Label("订阅读取失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("BoxJS 没能缓存这个订阅的内容。检查订阅链接后刷新，或删除它。")
                } actions: {
                    Button("刷新订阅") { if let group = subscriptionGroup { retry(group) } }
                }
            }
        }
    }

    private func statusBar(_ data: ListData) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(countText(data))
                Spacer(minLength: 12)
                Text(statusText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .frame(height: 29)
        }
        .background(.background)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ data: ListData) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("筛选", selection: $filter) {
                ForEach(availableFilters) { item in
                    Text("\(item.title) \(data.counts[item] ?? 0)").tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // The selected segment is a neutral pill, not an accent fill.
            .tint(nil)
            .help("筛选应用")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("从订阅地址刷新全部订阅", action: refreshAllSubscriptions)
            } label: {
                Label("重新载入", systemImage: "arrow.clockwise")
            } primaryAction: {
                reload()
            }
            .menuIndicator(.hidden)
            .help("重新载入 (⌘R)")

            Menu {
                Picker("排序方式", selection: sortBinding) {
                    Text(scope == .favorites ? "收藏顺序" : "订阅顺序").tag(AppSort.source)
                    Text("名称").tag(AppSort.name)
                    Text("上次运行").tag(AppSort.lastRun)
                    Text("会话数").tag(AppSort.sessions)
                }
                .pickerStyle(.inline)
            } label: {
                Label("排序方式", systemImage: "arrow.up.arrow.down")
            }
            .menuIndicator(.hidden)
            .help("排序方式")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                nav.showAddSubscription = true
            } label: {
                Label("添加订阅", systemImage: "plus")
            }
            .help("添加订阅 (⌘N)")

            if case .subscription = scope {
                Menu {
                    Button("刷新订阅") { if let group = subscriptionGroup { retry(group) } }
                    Button("拷贝订阅链接") {
                        PlatformBridge.copyToPasteboard(subscriptionURL ?? "")
                        toastManager.showToast(message: "已拷贝订阅链接")
                    }
                    if let repo = subscriptionGroup.flatMap({ catalogRepo($0) }), let url = URL(string: repo) {
                        Button("打开订阅主页") { PlatformBridge.open(url) }
                    }
                    Divider()
                    Button("删除订阅…", role: .destructive) { confirmDeleteSubscription = true }
                } label: {
                    Label("订阅", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                .help("订阅操作")
            }
        }
    }

    private var availableFilters: [AppFilter] {
        scope == .favorites ? [.all, .sessions, .failedToday] : AppFilter.allCases
    }

    private var sortBinding: Binding<AppSort> {
        Binding {
            guard let keyPath = sortOrder.first?.keyPath else { return .source }
            if keyPath == \AppRow.name as PartialKeyPath<AppRow> { return .name }
            if keyPath == \AppRow.lastRunDate as PartialKeyPath<AppRow> { return .lastRun }
            if keyPath == \AppRow.sessionCount as PartialKeyPath<AppRow> { return .sessions }
            return .source
        } set: { sort in
            switch sort {
            case .source: sortOrder = []
            case .name: sortOrder = [KeyPathComparator(\AppRow.name, comparator: .localizedStandard)]
            case .lastRun: sortOrder = [KeyPathComparator(\AppRow.lastRunDate, order: .reverse)]
            case .sessions: sortOrder = [KeyPathComparator(\AppRow.sessionCount, order: .reverse)]
            }
        }
    }

    // MARK: - Data

    private struct ListSection: Identifiable {
        let id: String
        let header: AppGroup?
        /// Rows shown (none while collapsed).
        let rows: [AppRow]
        /// Rows that pass the search and filter, shown or not.
        let matched: Int
        let collapsed: Bool
    }

    private struct ListData {
        var sections: [ListSection] = []
        var counts: [AppFilter: Int] = [:]
        var total = 0
        var isFiltering = false

        /// Visible rows in display order.
        var rows: [AppRow] { sections.flatMap(\.rows) }
        var matched: Int { sections.reduce(0) { $0 + $1.matched } }
        var isEmpty: Bool { sections.allSatisfy { $0.header == nil && $0.rows.isEmpty } }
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
            AppRow(
                id: id, app: app, groupName: group,
                sessionCount: sessionCounts[app.id] ?? 0,
                lastRun: lastRuns[app.id],
                isFavorite: favorites.contains(app.id),
                isQueued: runs.queuedAppIDs.contains(app.id)
            )
        }

        var base: [(id: String, header: AppGroup?, rows: [AppRow])] = []
        switch scope {
        case .all:
            base = catalog.groups.map { group in
                (group.id, group, group.apps.map { row($0, id: "\(group.id)\u{1}\($0.id)", group: group.name) })
            }
        case .favorites:
            let rows = (boxModel.boxData.usercfgs?.favapps ?? [])
                .compactMap { catalog.appsByID[$0] }
                .map { row($0, id: $0.id, group: catalog.groupNameByApp[$0.id] ?? "") }
            base = [("favorites", nil, rows)]
        case .subscription(let url):
            if let group = catalog.group(url: url) {
                base = [(url, nil, group.apps.map { row($0, id: $0.id, group: group.name) })]
            }
        }

        var data = ListData()
        let everything = base.flatMap(\.rows)
        data.total = everything.count
        data.counts = [
            .all: everything.count,
            .favorites: everything.filter(\.isFavorite).count,
            .sessions: everything.filter { $0.sessionCount > 0 }.count,
            .failedToday: everything.filter { failing.contains($0.app.id) }.count
        ]

        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let activeFilter = availableFilters.contains(filter) ? filter : .all
        data.isFiltering = !needle.isEmpty || activeFilter != .all
        func passes(_ row: AppRow) -> Bool {
            switch activeFilter {
            case .all: break
            case .favorites: if !row.isFavorite { return false }
            case .sessions: if row.sessionCount == 0 { return false }
            case .failedToday: if !failing.contains(row.app.id) { return false }
            }
            guard !needle.isEmpty else { return true }
            let app = row.app
            return app.name.lowercased().contains(needle)
                || app.id.lowercased().contains(needle)
                || app.author.lowercased().contains(needle)
                || Self.summary(of: app).lowercased().contains(needle)
        }

        let collapsed = collapsedGroups
        data.sections = base.compactMap { entry in
            var rows = entry.rows.filter(passes)
            if !sortOrder.isEmpty { rows.sort(using: sortOrder) }
            // While searching or filtering, groups without a match drop out and the rest open.
            if data.isFiltering && rows.isEmpty { return nil }
            let isCollapsed = !data.isFiltering && entry.header != nil && collapsed.contains(entry.id)
            return ListSection(id: entry.id, header: entry.header, rows: isCollapsed ? [] : rows,
                               matched: rows.count, collapsed: isCollapsed)
        }
        return data
    }

    private func apps(for ids: Set<AppRow.ID>, in data: ListData) -> [AppModel] {
        data.rows.filter { ids.contains($0.id) }.map(\.app)
    }

    private var iconDark: Bool { IconDarkness.isDark(colorScheme: colorScheme) }

    private func commandContext(_ data: ListData) -> AppCommandContext {
        let rows = data.rows.filter { selection.contains($0.id) }
        let apps = rows.map(\.app)
        return AppCommandContext(
            apps: apps,
            open: apps.first.map { app in { nav.open(.app(id: app.id)) } },
            quickLook: rows.first.map { row in { quickLookRow = row.id } }
        )
    }

    private func quickLookBinding(_ id: AppRow.ID) -> Binding<Bool> {
        Binding(get: { quickLookRow == id }, set: { if !$0, quickLookRow == id { quickLookRow = nil } })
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

    private func catalogRepo(_ group: AppGroup) -> String? {
        boxModel.boxData.appSubCaches[group.url ?? ""]?.repo.nilIfEmpty
    }

    // MARK: - Text

    private var title: String {
        switch scope {
        case .all: return "全部应用"
        case .favorites: return "收藏"
        case .subscription: return subscriptionGroup?.name ?? "订阅"
        }
    }

    private func subtitle(_ data: ListData) -> String {
        switch scope {
        case .all:
            return "\(data.total) 个应用 · \(catalog.subscriptionCount) 个订阅"
        case .favorites:
            return "\(data.total) 个应用"
        case .subscription:
            guard let group = subscriptionGroup else { return "" }
            return ([("\(data.total) 个应用")] + GroupHeader.meta(of: group)).joined(separator: " · ")
        }
    }

    private func countText(_ data: ListData) -> String {
        if data.isFiltering { return "找到 \(data.matched) 个" }
        let selected = data.rows.filter { selection.contains($0.id) }.count
        return "\(data.total) 个应用 · 已选 \(selected) 个"
    }

    private var statusText: String {
        if let loading = toastManager.loadingMessage { return loading }
        if let running = runs.records.first(where: \.isRunning) { return "正在运行「\(running.appName)」…" }
        return status ?? (singleKeys
            ? "↑↓ 或 J/K 移动 · 空格 快速查看 · ⌘↩ 运行 · 右键更多"
            : "↑↓ 移动 · ⌘Y 快速查看 · ⌘↩ 运行 · 右键更多")
    }

    private var clearTitle: String {
        pendingClear.count == 1 ? "清除「\(pendingClear[0].name)」的全部数据？" : "清除 \(pendingClear.count) 个应用的全部数据？"
    }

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

    // MARK: - Actions

    private func moveSelection(by delta: Int, in data: ListData) {
        let rows = data.rows
        guard !rows.isEmpty else { return }
        let current = rows.lastIndex { selection.contains($0.id) }
        let next = current.map { min(max($0 + delta, 0), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
        selection = [rows[next].id]
    }

    private func toggleFavorite(_ apps: [AppModel]) {
        guard !apps.isEmpty else { return }
        let added = AppActions.toggleFavorite(apps.map(\.id), boxModel: boxModel)
        let what = apps.count == 1 ? "「\(apps[0].name)」" : "\(apps.count) 个应用"
        say((added ? "已收藏" : "已取消收藏") + what)
    }

    private func toggleGroup(_ id: String) {
        var groups = collapsedGroups
        if groups.contains(id) { groups.remove(id) } else { groups.insert(id) }
        collapsedRaw = groups.sorted().joined(separator: "\n")
    }

    private func say(_ text: String, clearAfter seconds: Double = 8) {
        status = text
        statusTask?.cancel()
        statusTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { status = nil }
        }
    }

    private func reload() {
        say("正在从 BoxJS 重新载入…", clearAfter: 30)
        Task { @MainActor in
            await boxModel.fetchDataAsync()
            say("已从 BoxJS 重新载入")
        }
    }

    private func refreshAllSubscriptions() {
        say("正在从订阅地址刷新全部订阅…", clearAfter: 60)
        Task { @MainActor in
            let result = await boxModel.reloadAllAppSub()
            say(result == .refreshed ? "已刷新全部订阅" : "部分订阅没能刷新")
        }
    }

    private func retry(_ group: AppGroup) {
        guard let url = group.url else { return }
        say("正在重新获取「\(group.name)」…", clearAfter: 60)
        Task { @MainActor in
            let result = await boxModel.reloadAppSub(url: url)
            say(result == .refreshed ? "「\(group.name)」已刷新" : "「\(group.name)」没能刷新")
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

// MARK: - Semantic colours

/// Status colours from the design board; they don't follow the theme colour.
enum AppListTone {
    static let okDot = dynamic(0x16A34A, 0x22C55E)
    static let failDot = dynamic(0xDC2626, 0xF04438)
    static let failText = dynamic(0xB42318, 0xFCA5A5)
    static let warnText = dynamic(0x93370D, 0xFCD34D)
    static let warnIcon = dynamic(0xD97706, 0xF59E0B)
    static let offDot = dynamic(0xC7C7CC, 0x55555C)
    static let star = Color(nsColor: NSColor(srgbRed: 0xE0 / 255, green: 0xA1 / 255, blue: 0, alpha: 1))

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }
}

/// Text colours for a cell: on a selected row in a focused table the fill is
/// the theme colour, so text switches to the palette's on-fill colours.
private struct CellInk {
    let primary: Color
    let secondary: Color
    let onAccent: Bool

    init(_ prominence: BackgroundProminence, palette: AccentPalette) {
        onAccent = prominence == .increased
        primary = onAccent ? palette.onFill : Color.primary
        secondary = onAccent ? palette.onFillSecondary : Color.secondary
    }
}

// MARK: - Cells

struct AppNameCell: View {
    let app: AppModel
    /// Shown after the id (the subscription, in 收藏).
    var detail: String?
    let isDark: Bool

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentPalette) private var palette

    var body: some View {
        let ink = CellInk(prominence, palette: palette)
        HStack(spacing: 10) {
            AppIconView(app: app, size: 32, isDark: isDark)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                    .fontWeight(.medium)
                    .foregroundStyle(ink.primary)
                    .lineLimit(1)
                HStack(spacing: 0) {
                    Text(app.id)
                        .font(.system(size: 11, design: .monospaced))
                        .truncationMode(.middle)
                    if let detail, !detail.isEmpty {
                        Text(" · \(detail)")
                            .font(.subheadline)
                    }
                }
                .foregroundStyle(ink.secondary)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .help(app.author.asHandle)
    }
}

private struct DescriptionCell: View {
    let app: AppModel

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentPalette) private var palette

    var body: some View {
        let ink = CellInk(prominence, palette: palette)
        let summary = AppsListView.summary(of: app)
        if summary.isEmpty {
            // Most subscriptions (the official one included) describe no app; the
            // authors are the next most useful thing to show.
            Text(app.author.asHandle)
                .foregroundStyle(ink.onAccent ? AnyShapeStyle(ink.secondary) : AnyShapeStyle(.tertiary))
                .lineLimit(1)
                .help("这个应用没有说明")
        } else {
            Text(summary)
                .foregroundStyle(ink.secondary)
                .lineLimit(1)
                .help(summary)
        }
    }
}

private struct SessionCountCell: View {
    let count: Int

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentPalette) private var palette

    var body: some View {
        let ink = CellInk(prominence, palette: palette)
        HStack(spacing: 4) {
            Image(systemName: "person")
                .font(.system(size: 11))
            Text(count > 0 ? "\(count)" : "—")
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(ink.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 0 ? "\(count) 个会话" : "没有会话")
    }
}

/// Dot, result and time of the app's last run in Relay.
struct RunStatusCell: View {
    let record: RunRecord?
    let runnable: Bool
    var queued = false

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentPalette) private var palette

    var body: some View {
        let ink = CellInk(prominence, palette: palette)
        HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .overlay {
                    if ink.onAccent { Circle().strokeBorder(palette.onFill, lineWidth: 1.5).padding(-1.5) }
                }
            Text(result)
                .foregroundStyle(ink.onAccent ? ink.primary : (record?.failed == true ? AppListTone.failText : Color.primary))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let time {
                Text(time)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(ink.secondary)
            }
        }
        .font(.callout)
        .help(help)
    }

    private var result: String {
        if queued { return "等待运行…" }
        guard let record else { return runnable ? "还没运行过" : "无脚本" }
        if record.isRunning { return "运行中…" }
        return record.failed ? "失败" : "成功"
    }

    private var time: String? {
        guard !queued, let record, !record.isRunning else { return nil }
        return record.shortTime
    }

    private var dotColor: Color {
        if queued { return palette.fill.opacity(0.45) }
        guard let record else { return AppListTone.offDot }
        if record.isRunning { return palette.fill }
        return record.failed ? AppListTone.failDot : AppListTone.okDot
    }

    private var help: String {
        if queued { return "排在前面的脚本运行完后开始" }
        guard let record else { return runnable ? "还没有在 Relay 里运行过" : "这个应用没有脚本" }
        if let failure = record.failureSummary { return failure }
        return "\(record.startedAt.relayDateTime) · \(record.resultText) · \(record.durationText)"
    }
}

/// Kept for the app page and inspector: compact status glyph and time.
struct LastRunCell: View {
    let record: RunRecord?
    let runnable: Bool

    var body: some View {
        if let record {
            HStack(spacing: 6) {
                if record.isRunning {
                    ProgressView().controlSize(.mini)
                    Text("运行中").foregroundStyle(.secondary)
                } else {
                    Image(systemName: record.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(record.failed ? Color.red : Color.green)
                        .imageScale(.small)
                    Text(record.shortTime)
                        .monospacedDigit()
                        .foregroundStyle(record.failed ? Color.red : Color.secondary)
                }
            }
            .help(record.failureSummary ?? "\(record.resultText) · \(record.durationText)")
        } else {
            Text(runnable ? "—" : "无脚本")
                .foregroundStyle(.tertiary)
        }
    }
}

private struct FavoriteCell: View {
    let isFavorite: Bool

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentPalette) private var palette

    var body: some View {
        if isFavorite {
            Image(systemName: "star.fill")
                .font(.system(size: 12))
                .foregroundStyle(prominence == .increased ? palette.onFill : AppListTone.star)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("已收藏")
        }
    }
}

// MARK: - Group header

private struct GroupHeader: View {
    let group: AppGroup
    let count: Int
    let collapsed: Bool
    let canCollapse: Bool
    let toggle: () -> Void
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(!canCollapse)
            .opacity(canCollapse ? 1 : 0.4)
            .accessibilityLabel(collapsed ? "展开\(group.name)" : "收起\(group.name)")
            .help(collapsed ? "展开" : "收起")

            AppIconView(iconURL: group.iconURL, title: group.name, seed: group.id, size: 20)
            Text(group.name)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if group.isBroken {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AppListTone.warnIcon)
                    Text("更新失败：BoxJS 没能读取这个订阅")
                        .foregroundStyle(AppListTone.warnText)
                }
                .font(.callout)
                .lineLimit(1)
            } else {
                Text(Self.meta(of: group).joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if group.isBroken, group.url != nil {
                Button("重试", action: retry)
                    .controlSize(.small)
                    .help("重新获取这个订阅")
            }
        }
        .font(.body)
        .padding(.vertical, 6)
    }

    /// "chavyleung · 3 小时前更新".
    static func meta(of group: AppGroup) -> [String] {
        var parts: [String] = []
        if !group.author.isEmpty { parts.append(group.author) }
        if let updated = updatedText(group.updateTime) { parts.append(updated) }
        return parts
    }

    /// Formatters are costly to make and every header asks on each list update.
    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func updatedText(_ raw: String) -> String? {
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

// MARK: - Context menu

struct AppContextMenu: View {
    let apps: [AppModel]
    var quickLook: ((AppModel) -> Void)?
    var clearData: (([AppModel]) -> Void)?

    @EnvironmentObject var boxModel: BoxJsViewModel
    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @EnvironmentObject var toastManager: ToastManager

    var body: some View {
        if let first = apps.first {
            if apps.count == 1 {
                Button("打开") { nav.open(.app(id: first.id)) }
                if let quickLook {
                    Button("快速查看") { quickLook(first) }
                        .keyboardShortcut("y")
                }
            }
            Button(apps.count > 1 ? "运行 \(apps.count) 个脚本" : "运行脚本") {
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
