//
//  SidebarView.swift
//  RelayMac
//
//  The sidebar on the window's ground (方向 D): the BoxJS connection, a search
//  button for the command panel, the three sections, the subscriptions as
//  filters of the apps page, the activity card while scripts run, and the
//  tools at the bottom. Collapsed (⌃⌘S) it keeps the same items as a rail of
//  icons, just wide enough for the window buttons. Every item has a hover tip
//  (`SidebarTips`); in the rail it is the only place the names are.
//

import SwiftUI

struct SidebarView: View {
    @Environment(MacNavigator.self) var nav
    @EnvironmentObject var catalog: AppCatalog
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.openSettings) private var openSettings

    @State private var pendingDelete: AppGroup?

    static let width: CGFloat = 228
    /// Fits the traffic lights, which stay over the sidebar's top-left corner.
    static let railWidth: CGFloat = 80

    var body: some View {
        Group {
            if nav.sidebarExpanded {
                expanded
                    .transition(.opacity)
            } else {
                rail
                    .transition(.opacity)
            }
        }
        .frame(width: nav.sidebarExpanded ? Self.width : Self.railWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .confirmationDialog(
            "删除订阅「\(pendingDelete?.name ?? "")」？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let group = pendingDelete { delete(group) }
            }
        } message: {
            Text("订阅里的应用会从列表中移除，已保存的数据和会话不受影响。")
        }
    }

    private func toggle() {
        withAnimation(.easeOut(duration: 0.2)) { nav.sidebarExpanded.toggle() }
    }

    private var appsSelected: Bool { nav.sidebar == .allApps || nav.sidebar == .favorites }

    // MARK: Expanded

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 12) {
            topRow
            ConnectionButton()
            searchButton
            VStack(spacing: 1) {
                SidebarRow(title: "应用", systemImage: "square.grid.2x2", tip: appsTip, selected: appsSelected) {
                    nav.go(.allApps)
                } trailing: {
                    SidebarCount(catalog.appCount)
                }
                SidebarRow(title: "运行记录", systemImage: "waveform.path.ecg", tip: runsTip, selected: nav.sidebar == .runs) {
                    nav.go(.runs)
                } trailing: {
                    let failures = runs.unresolvedFailuresToday.count
                    if failures > 0 {
                        HStack(spacing: 5) {
                            RDot(color: RColor.errDot, size: 6)
                            Text("\(failures)")
                        }
                        .font(RFont.caption)
                        .foregroundStyle(RColor.err)
                        .accessibilityLabel("今天 \(failures) 个失败")
                    }
                }
                SidebarRow(title: "AI 助手", systemImage: "sparkles", tip: Self.assistantTip, selected: nav.sidebar == .assistant) {
                    nav.go(.assistant)
                } trailing: { EmptyView() }
                SidebarRow(title: "定时任务", systemImage: "clock", tip: tasksTip, selected: nav.sidebar == .tasks) {
                    nav.go(.tasks)
                } trailing: {
                    TasksSidebarCount()
                }
            }
            subscriptionsSection
            RunActivityCard()
            VStack(spacing: 1) {
                toolRow(.scripts, systemImage: "curlybraces")
                toolRow(.data, systemImage: "cylinder.split.1x2")
                toolRow(.logs, systemImage: "doc.text.magnifyingglass")
                toolRow(.backups, systemImage: "archivebox")
                SidebarRow(title: "设置", systemImage: "slider.horizontal.3", tip: Self.settingsTip, selected: false) {
                    openSettings()
                } trailing: { EmptyView() }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .frame(width: Self.width)
    }

    /// The traffic lights sit on the left of this row; the collapse button on the right.
    private var topRow: some View {
        HStack {
            Spacer()
            Button {
                SidebarTips.shared.clicked()
                toggle()
            } label: {
                Label("收起边栏", systemImage: "sidebar.left")
            }
            .buttonStyle(.rIcon(size: 26))
            .sidebarTip(SidebarTip("收起边栏", shortcut: "⌃⌘S"))
        }
        .frame(height: 28)
    }

    private var searchButton: some View {
        Button {
            SidebarTips.shared.clicked()
            QuickPanelController.shared.show(mode: .inApp)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                Text("搜索、运行或提问")
                    .font(RFont.small)
                Spacer(minLength: 4)
                RKbd("⌘K")
            }
            .foregroundStyle(RColor.text2)
            .padding(.leading, 9)
            .padding(.trailing, 6)
            .frame(height: 30)
            .background(RColor.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sidebarTip(Self.searchTip, delay: Self.expandedDelay)
    }

    // MARK: Subscriptions

    private var subscriptions: [AppGroup] {
        catalog.groups.filter { $0.url != nil }
    }

    private var subscriptionsSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                RCaption("订阅")
                Spacer()
                Button {
                    SidebarTips.shared.clicked()
                    nav.showAddSubscription = true
                } label: {
                    Label("添加订阅", systemImage: "plus")
                }
                .buttonStyle(.rIcon(size: 22))
                .sidebarTip(Self.addSubscriptionTip)
            }
            .padding(.leading, 9)
            .padding(.trailing, 2)
            .frame(height: 24)

            ScrollView {
                VStack(spacing: 1) {
                    ForEach(subscriptions) { group in
                        subscriptionRow(group)
                    }
                    if subscriptions.isEmpty && boxModel.isDataLoaded {
                        Button("添加第一个订阅…") { nav.showAddSubscription = true }
                            .buttonStyle(.rGhost)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func subscriptionRow(_ group: AppGroup) -> some View {
        let url = group.url ?? group.id
        return SidebarRow(title: group.name, tip: subscriptionTip(group), selected: nav.sidebar == .subscription(url)) {
            subscriptionSelect(group)
        } icon: {
            AppIconView(iconURL: group.iconURL, title: group.name, seed: group.id, size: 18)
        } trailing: {
            HStack(spacing: 6) {
                if group.isBroken {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(RColor.warn)
                        .accessibilityLabel("更新失败")
                }
                if !group.isBroken { SidebarCount(group.apps.count) }
            }
        }
        .contextMenu { subscriptionMenu(group) }
    }

    @ViewBuilder
    private func subscriptionMenu(_ group: AppGroup) -> some View {
        Button("刷新订阅") { refresh(group) }
        Button("拷贝订阅链接") {
            PlatformBridge.copyToPasteboard(group.url ?? "")
            toastManager.showToast(message: "已拷贝订阅链接")
        }
        Divider()
        Button("上移") { move(group, by: -1) }
            .disabled(subscriptions.first?.id == group.id)
        Button("下移") { move(group, by: 1) }
            .disabled(subscriptions.last?.id == group.id)
        Divider()
        Button("删除订阅…", role: .destructive) { pendingDelete = group }
    }

    private func subscriptionSelect(_ group: AppGroup) {
        let url = group.url ?? group.id
        nav.go(nav.sidebar == .subscription(url) ? .allApps : .subscription(url))
    }

    private func toolRow(_ item: SidebarItem, systemImage: String) -> some View {
        SidebarRow(title: item.title, systemImage: systemImage, tip: Self.toolTip(item), selected: nav.sidebar == item) {
            nav.go(item)
        } trailing: { EmptyView() }
    }

    // MARK: Tips

    /// Expanded rows already show their names, so their tips wait a little longer.
    static let expandedDelay: Duration = .milliseconds(700)
    static let assistantTip = SidebarTip("AI 助手", shortcut: "⌘3")
    static let settingsTip = SidebarTip("设置", shortcut: "⌘,")
    static let searchTip = SidebarTip("搜索、运行或提问", detail: "应用、脚本、问 AI", shortcut: "⌘K")
    static let addSubscriptionTip = SidebarTip("添加订阅", shortcut: "⌘N")

    private var appsTip: SidebarTip {
        SidebarTip("应用", detail: "\(catalog.appCount) 个", shortcut: "⌘1")
    }

    private var runsTip: SidebarTip {
        let failures = runs.unresolvedFailuresToday.count
        return SidebarTip("运行记录", detail: failures > 0 ? "今天 \(failures) 个失败" : nil, shortcut: "⌘2")
    }

    private var tasksTip: SidebarTip {
        SidebarTip("定时任务", detail: TasksSidebarCount.detail, shortcut: "⌘4")
    }

    private func subscriptionTip(_ group: AppGroup) -> SidebarTip {
        SidebarTip(group.name, detail: group.isBroken ? "读取失败，右键可以刷新" : "\(group.apps.count) 个应用")
    }

    static func toolTip(_ item: SidebarItem) -> SidebarTip {
        switch item {
        case .scripts: return SidebarTip("脚本", detail: "在 BoxJS 里运行一段脚本")
        case .data: return SidebarTip("数据", detail: "查看、修改 BoxJS 存的数据")
        case .logs: return SidebarTip("日志", detail: "Relay 自己的运行日志")
        case .backups: return SidebarTip("备份", detail: "BoxJS 全局备份与恢复")
        default: return SidebarTip(item.title)
        }
    }

    // MARK: Rail

    /// The same items as icons; titles and counts move into the tips.
    private var rail: some View {
        let failures = runs.unresolvedFailuresToday.count
        return VStack(spacing: 4) {
            // The traffic lights' row.
            Color.clear.frame(height: 28)
            RailButton(systemImage: "sidebar.left", tip: SidebarTip("展开边栏", shortcut: "⌃⌘S"), action: toggle)
            ConnectionButton(compact: true)
                .padding(.vertical, 4)
            RailButton(systemImage: "magnifyingglass", tip: Self.searchTip) {
                QuickPanelController.shared.show(mode: .inApp)
            }
            RailDivider()
            RailButton(systemImage: "square.grid.2x2", tip: appsTip, selected: appsSelected) {
                nav.go(.allApps)
            }
            RailButton(systemImage: "waveform.path.ecg", tip: runsTip, selected: nav.sidebar == .runs,
                       badge: failures > 0 ? RColor.errDot : nil) {
                nav.go(.runs)
            }
            RailButton(systemImage: "sparkles", tip: Self.assistantTip, selected: nav.sidebar == .assistant) {
                nav.go(.assistant)
            }
            RailButton(systemImage: "clock", tip: tasksTip, selected: nav.sidebar == .tasks) {
                nav.go(.tasks)
            }
            RailDivider()
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(subscriptions) { group in
                        let url = group.url ?? group.id
                        RailButton(tip: subscriptionTip(group), selected: nav.sidebar == .subscription(url),
                                   badge: group.isBroken ? RColor.warn : nil) {
                            subscriptionSelect(group)
                        } icon: {
                            AppIconView(iconURL: group.iconURL, title: group.name, seed: group.id, size: 20)
                        }
                        .contextMenu { subscriptionMenu(group) }
                    }
                    RailButton(systemImage: "plus", tip: Self.addSubscriptionTip) {
                        nav.showAddSubscription = true
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity, alignment: .top)
            RunActivityRail()
            RailDivider()
            railTool(.scripts, systemImage: "curlybraces")
            railTool(.data, systemImage: "cylinder.split.1x2")
            railTool(.logs, systemImage: "doc.text.magnifyingglass")
            railTool(.backups, systemImage: "archivebox")
            RailButton(systemImage: "slider.horizontal.3", tip: Self.settingsTip) { openSettings() }
        }
        .padding(.top, 6)
        .padding(.bottom, 12)
        .frame(width: Self.railWidth)
    }

    private func railTool(_ item: SidebarItem, systemImage: String) -> some View {
        RailButton(systemImage: systemImage, tip: Self.toolTip(item), selected: nav.sidebar == item) {
            nav.go(item)
        }
    }

    // MARK: Actions

    private func move(_ group: AppGroup, by delta: Int) {
        var urls = subscriptions.compactMap(\.url)
        guard let url = group.url, let index = urls.firstIndex(of: url) else { return }
        let target = index + delta
        guard urls.indices.contains(target) else { return }
        urls.swapAt(index, target)
        // The stored entries are rearranged, not rebuilt, so their fields are kept.
        boxModel.reorderAppSubs(urls: urls)
        Task { await boxModel.flushPendingDataUpdates() }
    }

    private func refresh(_ group: AppGroup) {
        guard let url = group.url else { return }
        Task { @MainActor in
            if await boxModel.reloadAppSub(url: url) == .refreshed {
                toastManager.showToast(message: "「\(group.name)」已刷新")
            }
        }
    }

    private func delete(_ group: AppGroup) {
        guard let url = group.url else { return }
        if nav.sidebar == .subscription(url) { nav.go(.allApps) }
        Task { await boxModel.deleteAppSub(url: url) }
        toastManager.showToast(message: "已删除订阅")
    }
}

// MARK: - Rows

/// One sidebar item: icon, title, a trailing count or badge; a soft fill when selected.
struct SidebarRow<Icon: View, Trailing: View>: View {
    let title: String
    let tip: SidebarTip
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var icon: Icon
    @ViewBuilder var trailing: Trailing

    @State private var hovering = false

    init(title: String, tip: SidebarTip, selected: Bool, action: @escaping () -> Void,
         @ViewBuilder icon: () -> Icon, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.tip = tip
        self.selected = selected
        self.action = action
        self.icon = icon()
        self.trailing = trailing()
    }

    var body: some View {
        Button {
            SidebarTips.shared.clicked()
            action()
        } label: {
            HStack(spacing: 9) {
                icon
                    .frame(width: 18, height: 18)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailing
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(selected ? RColor.press.opacity(0.7) : (hovering ? RColor.hover : .clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .sidebarTip(tip, delay: SidebarView.expandedDelay)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension SidebarRow where Icon == SidebarSymbol {
    init(title: String, systemImage: String, tip: SidebarTip, selected: Bool, action: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, tip: tip, selected: selected, action: action,
                  icon: { SidebarSymbol(name: systemImage) }, trailing: trailing)
    }
}

struct SidebarSymbol: View {
    let name: String
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(RColor.text2)
    }
}

/// One icon of the collapsed sidebar: the title is in its tip; a dot marks
/// failures or a broken subscription.
struct RailButton<Icon: View>: View {
    let tip: SidebarTip
    var selected = false
    var badge: Color? = nil
    let action: () -> Void
    @ViewBuilder var icon: Icon

    @State private var hovering = false

    var body: some View {
        Button {
            SidebarTips.shared.clicked()
            action()
        } label: {
            icon
                .frame(width: 40, height: 34)
                .background(selected ? RColor.press.opacity(0.7) : (hovering ? RColor.hover : .clear),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        RDot(color: badge, size: 7)
                            .padding(6)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .sidebarTip(tip)
        .accessibilityLabel(tip.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension RailButton where Icon == SidebarSymbol {
    init(systemImage: String, tip: SidebarTip, selected: Bool = false, badge: Color? = nil, action: @escaping () -> Void) {
        self.init(tip: tip, selected: selected, badge: badge, action: action) {
            SidebarSymbol(name: systemImage, size: 14.5)
        }
    }
}

private struct RailDivider: View {
    var body: some View {
        RColor.line.frame(width: 24, height: 1).padding(.vertical, 4)
    }
}

struct SidebarCount: View {
    let count: Int
    init(_ count: Int) { self.count = count }

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(RFont.caption)
                .monospacedDigit()
                .foregroundStyle(RColor.text2)
        }
    }
}

// MARK: - Connection

/// Which BoxJS the window talks to — the proxy tool's, or the one inside Relay
/// (local mode) — whether it answered, and a menu to reload, open it in the
/// browser or change where the data comes from.
private struct ConnectionButton: View {
    /// The rail's version: the proxy tool's icon with the status dot.
    var compact = false

    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var boxModel: BoxJsViewModel
    @Environment(\.openSettings) private var openSettings
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("重新载入") { boxModel.fetchData() }
            if apiManager.isLocal {
                Button("从代理工具的 BoxJS 导入…", action: openGeneralSettings)
            } else {
                Button("在浏览器中打开 BoxJS") {
                    if let url = URL(string: apiManager.baseURL) { PlatformBridge.open(url) }
                }
                Button("拷贝地址") { PlatformBridge.copyToPasteboard(apiManager.baseURL) }
            }
            Divider()
            Button("更改数据来源…", action: openGeneralSettings)
        } label: {
            if compact { compactLabel } else { fullLabel }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .sidebarTip(SidebarTip(envName, detail: compact ? statusLine : hostText),
                    delay: compact ? .milliseconds(450) : SidebarView.expandedDelay)
        .accessibilityLabel("数据来源：\(envName)，\(statusLine)")
    }

    private func openGeneralSettings() {
        UserDefaults.standard.set(SettingsPane.general.rawValue, forKey: SettingsPane.storageKey)
        openSettings()
    }

    @ViewBuilder
    private var sourceIcon: some View {
        if apiManager.isLocal {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(RColor.text2)
                .frame(width: 26, height: 26)
                .background(RColor.sunken, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
        } else {
            AppIconView(iconURL: envIconURL, title: envName, seed: envName, size: 26)
        }
    }

    private var compactLabel: some View {
        sourceIcon
            .overlay(alignment: .bottomTrailing) {
                RDot(color: statusColor, size: 8)
                    .overlay(Circle().strokeBorder(RColor.ground, lineWidth: 1.5))
                    .offset(x: 3, y: 3)
            }
            .frame(width: 40, height: 40)
            .background(hovering ? RColor.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
    }

    private var fullLabel: some View {
            HStack(spacing: 10) {
                sourceIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(envName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(RColor.text)
                    HStack(spacing: 5) {
                        RDot(color: statusColor, size: 6)
                        Text(statusLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(RColor.text2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(RColor.text2)
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            .background(hovering ? RColor.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
    }

    private var envName: String {
        if apiManager.isLocal { return "本机" }
        let env = boxModel.boxData.syscfgs?.env ?? ""
        return env.isEmpty ? "BoxJS" : env
    }

    /// The proxy tool's icon from BoxJS (`syscfgs.envs`; the last one is the colour variant).
    private var envIconURL: URL? {
        let env = boxModel.boxData.syscfgs?.env ?? ""
        guard let match = boxModel.boxData.syscfgs?.envs?.first(where: { $0.id.caseInsensitiveCompare(env) == .orderedSame }),
              let icon = match.icons?.last(where: { !$0.isEmpty }) else { return nil }
        return URL(string: icon)
    }

    private var hostText: String {
        guard apiManager.isApiUrlSet() else { return "未配置" }
        if apiManager.isLocal { return "BoxJS 在 Relay 里运行" }
        let base = apiManager.baseURL
        return URL(string: base)?.host(percentEncoded: false).map { host in
            URL(string: base)?.port.map { "\(host):\($0)" } ?? host
        } ?? base
    }

    private var statusColor: Color {
        guard apiManager.isApiUrlSet() else { return RColor.warn }
        return boxModel.isDataLoaded ? RColor.okDot : RColor.off
    }

    private var statusLine: String {
        guard apiManager.isApiUrlSet() else { return "还没有设置 BoxJS 地址" }
        if apiManager.isLocal { return boxModel.isDataLoaded ? "这台 Mac" : "正在载入" }
        return boxModel.isDataLoaded ? "BoxJS 已连接" : "正在连接 \(hostText)"
    }
}

// MARK: - Activity card

/// The run going on now (and its place in a batch), then the result for a while.
struct RunActivityCard: View {
    @ObservedObject private var activity = RunActivity.shared
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.accentPalette) private var palette

    var body: some View {
        if let batch = activity.batch {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if batch.finished {
                        Image(systemName: batch.failures > 0 ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(batch.failures > 0 ? RColor.errDot : RColor.okDot)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    Text(Self.title(batch))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(RColor.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if batch.finished {
                        Button {
                            activity.dismiss()
                        } label: {
                            Label("关闭", systemImage: "xmark")
                        }
                        .buttonStyle(.rIcon(size: 18))
                    }
                }
                Text(Self.line(batch, runs: runs))
                    .font(RFont.caption)
                    .foregroundStyle(batch.finished && batch.failures > 0 ? RColor.err : RColor.text2)
                    .lineLimit(2)
                if batch.finished, let id = batch.recordID {
                    Button("查看日志") {
                        AppServices.shared.nav.open(.run(id: id))
                        activity.dismiss()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.text)
                    .padding(.top, 2)
                }
                if !batch.finished {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .rCard()
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    static func title(_ batch: RunActivity.Batch) -> String {
        if batch.finished {
            return batch.names.count > 1 ? "\(batch.names.count) 个应用运行完成" : "运行完成"
        }
        let name = batch.names.indices.contains(batch.index) ? batch.names[batch.index] : ""
        return "正在运行 \(name)"
    }

    static func line(_ batch: RunActivity.Batch, runs: RunHistory) -> String {
        if batch.finished {
            if batch.names.count > 1 {
                return batch.failures > 0 ? "\(batch.failures) 个失败：\(batch.failureSummary ?? "")" : "全部成功"
            }
            return batch.failures > 0 ? (batch.failureSummary ?? "运行失败") : "\(batch.names.first ?? "") · 成功"
        }
        if batch.names.count > 1 {
            return "第 \(batch.index + 1) / \(batch.names.count) 个 · 后面的排队等待"
        }
        return runs.records.first(where: \.isRunning)?.scriptFileName ?? "运行中…"
    }
}

/// The activity card as one icon in the rail: a spinner while scripts run, the
/// result for a while after; the tip says what, a click opens the run.
private struct RunActivityRail: View {
    @ObservedObject private var activity = RunActivity.shared
    @ObservedObject private var runs = RunHistory.shared

    var body: some View {
        if let batch = activity.batch {
            RailButton(tip: SidebarTip(RunActivityCard.title(batch), detail: RunActivityCard.line(batch, runs: runs)),
                       badge: batch.finished && batch.failures > 0 ? RColor.errDot : nil) {
                if batch.finished, let id = batch.recordID {
                    AppServices.shared.nav.open(.run(id: id))
                    activity.dismiss()
                } else {
                    AppServices.shared.nav.go(.runs)
                }
            } icon: {
                if batch.finished {
                    Image(systemName: batch.failures > 0 ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(batch.failures > 0 ? RColor.errDot : RColor.okDot)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .transition(.opacity)
        }
    }
}
