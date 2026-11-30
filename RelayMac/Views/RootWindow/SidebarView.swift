//
//  SidebarView.swift
//  RelayMac
//
//  Native source list: library, subscriptions (drag to reorder), tools, and
//  the BoxJS connection at the bottom. On macOS 26 the system renders the
//  column as Liquid Glass; rows use stock `Label`s and `.badge`.
//

import SwiftUI

struct SidebarView: View {
    @EnvironmentObject var nav: MacNavigator
    @EnvironmentObject var catalog: AppCatalog
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @ObservedObject private var runs = RunHistory.shared

    @State private var pendingDelete: AppGroup?

    var body: some View {
        List(selection: $nav.sidebar) {
            Section {
                libraryRow(.favorites, count: favoriteCount)
                libraryRow(.allApps, count: catalog.appCount)
                runsRow
                libraryRow(.assistant)
            }

            Section("订阅") {
                ForEach(subscriptions) { group in
                    subscriptionRow(group)
                }
                .onMove(perform: moveSubscriptions)
            }

            Section("工具") {
                libraryRow(.scripts)
                libraryRow(.data)
                libraryRow(.backups)
                libraryRow(.logs)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ConnectionFooter()
        }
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

    private var subscriptions: [AppGroup] {
        catalog.groups.filter { $0.url != nil }
    }

    private var favoriteCount: Int {
        (boxModel.boxData.usercfgs?.favapps ?? []).filter { catalog.appsByID[$0] != nil }.count
    }

    // MARK: Rows

    private func libraryRow(_ item: SidebarItem, count: Int = 0) -> some View {
        Label {
            Text(item.title)
        } icon: {
            Image(systemName: item.systemImage)
                .foregroundStyle(.accentText)
        }
        .badge(count)
        .help(item.shortcutHelp)
        .tag(item)
    }

    private var runsRow: some View {
        let failures = runs.unresolvedFailuresToday.count
        return Label {
            Text(SidebarItem.runs.title)
        } icon: {
            Image(systemName: SidebarItem.runs.systemImage)
                .foregroundStyle(.accentText)
        }
        .badge(failures)
        .badgeProminence(.increased)
        .help(failures > 0 ? "今天有 \(failures) 个脚本运行失败" : SidebarItem.runs.shortcutHelp)
        .accessibilityValue(failures > 0 ? "\(failures) 次失败" : "")
        .tag(SidebarItem.runs)
    }

    private func subscriptionRow(_ group: AppGroup) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(group.name)
                    .lineLimit(1)
                if group.isBroken {
                    Spacer(minLength: 4)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AppListTone.warnIcon)
                        .accessibilityLabel("更新失败")
                }
            }
        } icon: {
            AppIconView(iconURL: group.iconURL, title: group.name, seed: group.id, size: 18)
        }
        .badge(group.isBroken ? 0 : group.apps.count)
        .help(group.isBroken ? "订阅读取失败，右键可以刷新" : group.name)
        .tag(SidebarItem.subscription(group.url ?? group.id))
        .contextMenu {
            Button("刷新订阅") { refresh(group) }
            Button("拷贝订阅链接") {
                PlatformBridge.copyToPasteboard(group.url ?? "")
                toastManager.showToast(message: "已拷贝订阅链接")
            }
            Divider()
            Button("删除订阅…", role: .destructive) { pendingDelete = group }
        }
    }

    // MARK: Actions

    private func moveSubscriptions(from source: IndexSet, to destination: Int) {
        var urls = subscriptions.compactMap(\.url)
        urls.move(fromOffsets: source, toOffset: destination)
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

// MARK: - Connection footer

/// Which BoxJS the window talks to: proxy tool, address and whether the last
/// load worked. A menu, like the account switcher at the bottom of Mail.
private struct ConnectionFooter: View {
    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var boxModel: BoxJsViewModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Menu {
            Button("重新载入") { boxModel.fetchData() }
            Button("在浏览器中打开 BoxJS") {
                if let url = URL(string: apiManager.baseURL) { PlatformBridge.open(url) }
            }
            Button("拷贝地址") { PlatformBridge.copyToPasteboard(apiManager.baseURL) }
            Divider()
            Button("更改 BoxJS 地址…") { openSettings() }
        } label: {
            HStack(spacing: 8) {
                AppIconView(iconURL: envIconURL, title: envName, seed: envName, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(envName)
                        .fontWeight(.medium)
                        .foregroundStyle(.primary)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(hostText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .help("切换 BoxJS 连接，当前 \(envName)，\(statusText)")
        .accessibilityLabel("BoxJS 连接：\(envName)，\(statusText)")
    }

    private var envName: String {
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
        let base = apiManager.baseURL
        return URL(string: base)?.host(percentEncoded: false).map { host in
            URL(string: base)?.port.map { "\(host):\($0)" } ?? host
        } ?? base
    }

    private var statusColor: Color {
        guard apiManager.isApiUrlSet() else { return AppListTone.warnIcon }
        return boxModel.isDataLoaded ? AppListTone.okDot : AppListTone.offDot
    }

    private var statusText: String {
        guard apiManager.isApiUrlSet() else { return "未配置" }
        return boxModel.isDataLoaded ? "已连接" : "连接中"
    }
}
