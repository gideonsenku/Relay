//
//  ProfileView.swift
//  NEBox
//
//  Created by Senku on 2024.
//

import SwiftUI
import SDWebImageSwiftUI
import UniformTypeIdentifiers
import PhotosUI
import MessageUI

// MARK: - Profile Main View

struct ProfileView: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var apiManager: ApiManager
    @ObservedObject private var cloud = CloudSync.shared

    @State private var showEditProfile = false
    @State private var showImportBak = false
    @State private var showApiSettings = false
    @State private var importBakText = ""
    @State private var showImportFilePickerBak = false
    @State private var editName = ""
    @State private var editIcon = ""
    @State private var showCreateBak = false
    @State private var newBakName = ""
    @State private var showDeleteBakConfirm = false
    @State private var deletingBakId = ""
    @State private var deletingBakName = ""
    @State private var backupOpenRowId: String?
    @State private var navBarProgress: CGFloat = 0
    /// The navigation bar's lower edge on screen: the top of this page's safe area.
    @State private var navBarBottom: CGFloat = 0
    @State private var localAvatar: UIImage? = AvatarStorage.load()

    /// 昵称淡入的滚动行程（pt）。
    private static let navBarFadeTravel: CGFloat = 56

    var body: some View {
        neboxTabRootNavigationContainer {
            ZStack(alignment: .top) {
                RelayPageBackground()

                // Fills the safe area, so its top is the bar's lower edge.
                GeometryReader { geo in
                    let top = geo.frame(in: .global).minY
                    Color.clear
                        .onAppear { navBarBottom = top }
                        .onChange(of: top) { navBarBottom = $0 }
                }
                .allowsHitTesting(false)

                ScrollView {
                    VStack(spacing: 16) {
                        ProfileHeaderCard(
                            usercfgs: boxModel.boxData.usercfgs,
                            apiUrl: apiManager.apiUrl,
                            localAvatar: localAvatar,
                            onEdit: presentEditProfile,
                            scrollProgress: navBarProgress
                        )
                        .background(
                            GeometryReader { geo in
                                let minY = geo.frame(in: .global).minY
                                Color.clear
                                    .onChange(of: minY) { newMinY in
                                        // distance > 0: the card is below the bar (progress 0);
                                        // it fades in over the next `navBarFadeTravel` points.
                                        let distance = newMinY - navBarBottom
                                        navBarProgress = max(0, min(1, -distance / Self.navBarFadeTravel))
                                    }
                            }
                        )

                        ProfileStatsRow(
                            appCount: boxModel.cachedApps.count,
                            subCount: boxModel.cachedAppSubSummaries.count,
                            sessionCount: boxModel.boxData.sessions.count
                        )

                        ProfileQuickActions()

                        ProfileBackupSection(
                            backups: boxModel.boxData.globalbaks,
                            cloudIDs: Set(cloud.cloudBackups.map(\.id)),
                            onImport: { showImportBak = true },
                            onCreate: presentCreateBackup,
                            onRevert: revertBackup,
                            onExport: exportBackup,
                            onDelete: confirmDeleteBackup,
                            formatTime: formatBackupTime,
                            openRowId: $backupOpenRowId
                        )

                        ProfileOtherSection()

                        ProfileVersionFooter()

                        Color.clear.frame(height: adaptiveBottomInset())
                    }
                    .padding(.horizontal, 20)
                }
                .relaySoftScrollEdge()
                .simultaneousGesture(
                    TapGesture().onEnded {
                        if backupOpenRowId != nil {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                backupOpenRowId = nil
                            }
                        }
                    }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 5).onChanged { _ in
                        if backupOpenRowId != nil {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                backupOpenRowId = nil
                            }
                        }
                    }
                )

            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Avatar and name take the title's place once the profile card has
                // scrolled under the bar. Toolbar items drop transitions, so the item
                // stays and fades.
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        navBarAvatar
                            .frame(width: 26, height: 26)
                            .clipShape(Circle())
                        Text(boxModel.boxData.usercfgs?.name ?? "大侠, 请留名!")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.textPrimary)
                            .lineLimit(1)
                    }
                    .opacity(navBarProgress > 0.5 ? 1 : 0)
                    .animation(.easeInOut(duration: 0.22), value: navBarProgress > 0.5)
                    .accessibilityHidden(navBarProgress <= 0.5)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showApiSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .medium))
                    }
                }
            }
            .sheet(isPresented: $showEditProfile) {
                EditProfileSheet(
                    name: $editName,
                    icon: $editIcon,
                    localAvatar: localAvatar,
                    onSave: saveProfile,
                    onCancel: { showEditProfile = false },
                    onAvatarPicked: { image in
                        if AvatarStorage.save(image) {
                            localAvatar = image
                            cloud.avatarChanged()
                        }
                    },
                    onAvatarRemoved: {
                        AvatarStorage.delete()
                        localAvatar = nil
                        cloud.avatarChanged()
                    }
                )
            }
            // An avatar set on another device arrived through iCloud.
            .onChange(of: cloud.avatarRevision) { _ in localAvatar = AvatarStorage.load() }
            .sheet(isPresented: $showImportBak) {
                ImportBackupSheet(
                    importText: $importBakText,
                    showFilePicker: $showImportFilePickerBak,
                    onImport: performImportBak,
                    onCancel: cancelImport
                )
                .neboxMediumSheet()
            }
            .sheet(isPresented: $showApiSettings) {
                ApiSettingsView()
            }
            .alert("创建备份", isPresented: $showCreateBak) {
                TextField("备份名称", text: $newBakName)
                Button("取消", role: .cancel) { newBakName = "" }
                Button("创建") { createBackup() }
            } message: {
                Text("请输入备份名称")
            }
            .alert("确认删除", isPresented: $showDeleteBakConfirm) {
                Button("删除", role: .destructive) {
                    let id = deletingBakId
                    Task { await boxModel.delGlobalBak(id: id) }
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("删除后无法恢复，确定要删除「\(deletingBakName)」吗？")
            }
        }
        .neboxLiquidGlassTabBarChrome()
    }
}

private extension ProfileView {
    /// 导航栏内容槽里的小头像（原 ProfileNavBar.navAvatarView 的等价物）。
    @ViewBuilder
    var navBarAvatar: some View {
        if let avatar = localAvatar {
            Image(uiImage: avatar)
                .resizable()
                .scaledToFill()
        } else if let iconUrl = boxModel.boxData.usercfgs?.icon,
                  !iconUrl.isEmpty,
                  let url = URL(string: iconUrl) {
            WebImage(url: url)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: [.accent, .accentDark],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                Image(systemName: "person.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.onAccent)
            }
        }
    }
}

// MARK: - ProfileView Actions

private extension ProfileView {
    func presentEditProfile() {
        editName = boxModel.boxData.usercfgs?.name ?? ""
        editIcon = boxModel.boxData.usercfgs?.icon ?? ""
        showEditProfile = true
    }

    func saveProfile() {
        showEditProfile = false
        Task {
            let r1 = await boxModel.updateDataAsync(path: "usercfgs.name", data: editName)
            let r2 = await boxModel.updateDataAsync(path: "usercfgs.icon", data: editIcon)
            if case .failure = r1 { toastManager.showToast(message: "保存失败"); return }
            if case .failure = r2 { toastManager.showToast(message: "保存失败"); return }
            toastManager.showToast(message: "保存成功!")
        }
    }

    func presentCreateBackup() {
        newBakName = "全局备份 \((boxModel.boxData.globalbaks?.count ?? 0) + 1)"
        showCreateBak = true
    }

    func createBackup() {
        let name = newBakName.trimmingCharacters(in: .whitespacesAndNewlines)
        newBakName = ""
        Task {
            await boxModel.saveGlobalBak(name: name.isEmpty ? nil : name)
        }
    }

    func performImportBak() {
        guard !importBakText.isEmpty else { return }
        Task {
            await boxModel.impGlobalBak(bakData: importBakText)
            showImportBak = false
            importBakText = ""
        }
    }

    func cancelImport() {
        showImportBak = false
        importBakText = ""
    }

    // H6 fix: perform() already shows failure toast internally;
    // only show success toast when the API call actually succeeds.
    func revertBackup(_ id: String) {
        Task {
            do {
                let boxdata: BoxDataResp = try await NetworkProvider.request(.revertGlobalBak(id: id))
                await MainActor.run { boxModel.boxData = boxdata }
                toastManager.showToast(message: "已恢复备份")
            } catch {
                toastManager.showToast(message: "恢复备份失败")
            }
        }
    }

    func exportBackup(_ backup: GlobalBackup) {
        toastManager.showLoading(message: "正在加载…")
        Task {
            do {
                let data: JSONValue = try await NetworkProvider.request(.loadGlobalBak(id: backup.id))
                let jsonData = Data(data.prettyJSONText.utf8)
                // H5 fix: sanitize filename and use try (not try?)
                let safeName = backup.name.replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: ":", with: "_")
                let fileName = "\(safeName)_\(backup.id).json"
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
                try jsonData.write(to: tempURL)
                await MainActor.run {
                    toastManager.hideLoading()
                    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                          let rootVC = scene.windows.first?.rootViewController else { return }
                    let presenter = rootVC.presentedViewController ?? rootVC
                    let ac = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
                    // H4 fix: clean up temp file after share sheet dismisses
                    ac.completionWithItemsHandler = { _, _, _, _ in
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                    presenter.present(ac, animated: true)
                }
            } catch {
                await MainActor.run {
                    toastManager.hideLoading()
                    toastManager.showToast(message: "导出失败")
                }
            }
        }
    }

    func confirmDeleteBackup(_ id: String) {
        deletingBakId = id
        if let bak = boxModel.boxData.globalbaks?.first(where: { $0.id == id }) {
            deletingBakName = bak.name
        }
        showDeleteBakConfirm = true
    }
}

// MARK: - ProfileView Helpers

private extension ProfileView {
    static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let isoFallback = ISO8601DateFormatter()

    static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    func formatBackupTime(_ isoString: String) -> String {
        if let date = Self.isoFractional.date(from: isoString) {
            return Self.displayFormatter.string(from: date)
        }
        if let date = Self.isoFallback.date(from: isoString) {
            return Self.displayFormatter.string(from: date)
        }
        return isoString
    }
}


// MARK: - Profile Header Card

private struct ProfileHeaderCard: View {
    let usercfgs: UserConfig?
    let apiUrl: String?
    var localAvatar: UIImage?
    let onEdit: () -> Void
    var scrollProgress: CGFloat = 0

    var body: some View {
        HStack(spacing: 16) {
            avatarView
                .scaleEffect(1 - 0.15 * scrollProgress)
                .opacity(1 - Double(scrollProgress) * 0.6)

            VStack(alignment: .leading, spacing: 4) {
                Text(usercfgs?.name ?? "大侠, 请留名!")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.textPrimary)
                    .opacity(1 - Double(scrollProgress) * 0.6)

                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.system(size: 11))
                    Text(apiUrl ?? "未连接")
                        .lineLimit(1)
                }
                .font(.system(size: 12))
                .foregroundColor(.textTertiary)
            }

            Spacer()

            Button(action: onEdit) {
                Image(systemName: "pencil.circle.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.accent.opacity(0.8))
            }
        }
        .padding(16)
        .background(Color.bgCard)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }

    @ViewBuilder
    private var avatarView: some View {
        if let avatar = localAvatar {
            Image(uiImage: avatar)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
        } else if let iconUrl = usercfgs?.icon,
           !iconUrl.isEmpty,
           let url = URL(string: iconUrl) {
            WebImage(url: url)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
        } else {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: [.accent, .accentDark],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(width: 64, height: 64)
                Image(systemName: "person.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.onAccent)
            }
            .overlay(Circle().stroke(Color.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
        }
    }
}

// MARK: - Profile Stats Row

private struct ProfileStatsRow: View {
    let appCount: Int
    let subCount: Int
    let sessionCount: Int

    var body: some View {
        HStack(spacing: 12) {
            StatCard(icon: "app.badge", label: "应用", count: appCount, color: .accent)
            StatCard(icon: "square.stack", label: "订阅", count: subCount, color: Color.accentCoral)
            StatCard(icon: "person.2", label: "会话", count: sessionCount, color: Color.accent)
        }
    }
}

// MARK: - Stat Card

private struct StatCard: View {
    let icon: String
    let label: String
    let count: Int
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundColor(color)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.textPrimary)
            }
            HStack {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(.textTertiary)
                Spacer()
            }
        }
        .padding(12)
        .background(Color.bgCard)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.03), radius: 4, y: 1)
    }
}

// MARK: - Quick Actions Card

private struct ProfileQuickActions: View {
    @ObservedObject private var cloud = CloudSync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("工具")
                .font(.system(size: 13, weight: .medium))
                .relayWallpaperAwareForeground(.textTertiary, secondary: true)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink(destination: PreferencesView()) {
                    ActionRow(icon: "slider.horizontal.3", title: "偏好设置", subtitle: "自定义 BoxJs 行为", iconColor: .gray)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: AssistantSettingsView(embedded: true)) {
                    ActionRow(icon: "sparkles", title: "AI 助手", subtitle: "配置 API 地址、Key、协议与模型", iconColor: .indigo)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: CloudSyncView()) {
                    ActionRow(icon: "icloud", title: "iCloud 同步", subtitle: cloud.summary, iconColor: .cyan)
                }
                .accessibilityIdentifier("profile.cloud")
                Divider().padding(.leading, 52)

                NavigationLink(destination: ScriptEditorView()) {
                    ActionRow(icon: "chevron.left.forwardslash.chevron.right", title: "脚本编辑", subtitle: "编辑和运行脚本", iconColor: .green)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: DataViewerView()) {
                    ActionRow(icon: "cylinder", title: "数据查看", subtitle: "查看存储数据", iconColor: .purple)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: LogViewerView()) {
                    ActionRow(icon: "doc.text.magnifyingglass", title: "日志", subtitle: "查看和导出应用日志", iconColor: .orange)
                }
            }
            .background(Color.bgCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

        }
    }
}

// MARK: - Other Section

private struct ProfileOtherSection: View {
    @EnvironmentObject var toastManager: ToastManager
    @State private var showMail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("其他")
                .font(.system(size: 13, weight: .medium))
                .relayWallpaperAwareForeground(.textTertiary, secondary: true)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                Button(action: openFeedback) {
                    ActionRow(icon: "envelope.fill", title: "意见反馈", subtitle: "邮件直达开发者（自动附上日志）", iconColor: .blue)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 52)

                Link(destination: URL(string: "https://ifdian.net/a/gidoensenku")!) {
                    ActionRow(icon: "heart.fill", title: "赞助开发者", subtitle: "请开发者喝杯咖啡", iconColor: .red)
                }
                Divider().padding(.leading, 52)

                Link(destination: URL(string: "https://github.com/gideonsenku/Relay")!) {
                    ActionRow(icon: "star.fill", title: "仓库 Star", subtitle: "在 GitHub 上支持我们", iconColor: .orange)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: VersionHistoryView()) {
                    ActionRow(icon: "clock.arrow.circlepath", title: "BoxJs 更新日志", subtitle: "查看版本历史和更新内容", iconColor: .mint)
                }
                Divider().padding(.leading, 52)

                Link(destination: URL(string: "tg://resolve?domain=Relay_Group")!) {
                    ActionRow(icon: "paperplane.fill", title: "加入 Telegram 群组", subtitle: "交流反馈与功能建议", iconColor: .blue)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: DisclaimerView()) {
                    ActionRow(icon: "exclamationmark.triangle.fill", title: "免责声明", subtitle: "使用条款与责任说明", iconColor: .yellow)
                }
                Divider().padding(.leading, 52)

                NavigationLink(destination: AcknowledgementsView()) {
                    ActionRow(icon: "hands.clap", title: "致谢", subtitle: "感谢所有贡献者", iconColor: .pink)
                }
            }
            .background(Color.bgCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .sheet(isPresented: $showMail) {
            MailComposeView(
                recipient: FeedbackMail.recipient,
                subject: FeedbackMail.subject,
                body: FeedbackMail.body,
                logData: LogManager.shared.exportLogData(),
                onFinish: { showMail = false }
            )
            .ignoresSafeArea()
        }
    }

    /// 意见反馈入口：优先应用内原生撰写页（可附日志），无 Apple Mail 账户回退 mailto:，
    /// 再不行则复制邮箱到剪贴板并提示。
    private func openFeedback() {
        if MFMailComposeViewController.canSendMail() {
            showMail = true
        } else if let url = FeedbackMail.mailtoURL, UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else {
            UIPasteboard.general.string = FeedbackMail.recipient
            toastManager.showToast(message: "已复制反馈邮箱：\(FeedbackMail.recipient)")
        }
    }
}

// MARK: - Action Row

private struct ActionRow: View {
    let icon: String
    let title: String
    let subtitle: String
    var iconColor: Color = .accent

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.bgMuted)
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundColor(iconColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(.textTertiary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.textInactive)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Backup Section

private struct ProfileBackupSection: View {
    let backups: [GlobalBackup]?
    /// Backups with a copy in iCloud.
    let cloudIDs: Set<String>
    let onImport: () -> Void
    let onCreate: () -> Void
    let onRevert: (String) -> Void
    let onExport: (GlobalBackup) -> Void
    let onDelete: (String) -> Void
    let formatTime: (String) -> String

    @Binding var openRowId: String?
    @State private var selectedBackup: GlobalBackup?
    @State private var navigateToDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("备份")
                    .font(.system(size: 13, weight: .medium))
                    .relayWallpaperAwareForeground(.textTertiary, secondary: true)

                Spacer()

                HStack(spacing: 16) {
                    Button(action: onImport) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 12))
                            Text("导入")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(.accent)
                    }

                    Button(action: onCreate) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 12))
                            Text("创建")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(.accent)
                    }
                }
            }
            .padding(.horizontal, 4)

            if let baks = backups, !baks.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(baks.enumerated()), id: \.element.id) { index, bak in
                        SwipeActionRow(
                            rowId: bak.id,
                            content: {
                                BackupRow(backup: bak, inCloud: cloudIDs.contains(bak.id), formatTime: formatTime)
                            },
                            actions: [
                                SwipeAction(title: "恢复", icon: "arrow.counterclockwise", color: .accent) {
                                    onRevert(bak.id)
                                },
                                SwipeAction(title: "导出", icon: "square.and.arrow.up", color: .orange) {
                                    onExport(bak)
                                },
                                SwipeAction(title: "删除", icon: "trash", color: .red) {
                                    onDelete(bak.id)
                                }
                            ],
                            onTap: {
                                selectedBackup = bak
                                // Must carry an animation for Transmission to animate the push.
                                withAnimation { navigateToDetail = true }
                            },
                            openRowId: $openRowId
                        )

                        if index < baks.count - 1 {
                            Divider().padding(.leading, 52)
                        }
                    }
                }
                .background(
                    NavigationLink(
                        destination: Group {
                            if let backup = selectedBackup {
                                BackupDetailView(backup: backup)
                            }
                        },
                        isActive: $navigateToDetail
                    ) { EmptyView() }
                    .hidden()
                )
                .background(Color.bgCard)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onChange(of: navigateToDetail) { isNavigating in
                    if isNavigating && openRowId != nil {
                        openRowId = nil
                    }
                }
            } else {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "externaldrive.badge.timemachine")
                            .font(.system(size: 32))
                            .foregroundColor(.textTertiary.opacity(0.5))
                        Text("暂无备份")
                            .font(.system(size: 13))
                            .foregroundColor(.textTertiary)
                    }
                    .padding(.vertical, 32)
                    Spacer()
                }
                .background(Color.bgCard)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}

// MARK: - Backup Row

private struct BackupRow: View {
    let backup: GlobalBackup
    /// It has a copy in iCloud.
    let inCloud: Bool
    let formatTime: (String) -> String

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentLight)
                    .frame(width: 36, height: 36)
                    .overlay(
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 14))
                            .foregroundColor(Color.accent)
                    )
                if inCloud {
                    Image(systemName: "checkmark.icloud.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.accent)
                        .background(Circle().fill(Color.bgCard).padding(-1.5))
                        .offset(x: 4, y: 4)
                        .accessibilityLabel("已存到 iCloud")
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(backup.name)
                    .font(.system(size: 15))
                    .foregroundColor(.textPrimary)
                    .lineLimit(1)

                if let createTime = backup.createTime {
                    Text(formatTime(createTime))
                        .font(.system(size: 12))
                        .foregroundColor(.textTertiary)
                }
            }

            Spacer()

            if let tags = backup.tags?.filter({ !$0.isEmpty }), !tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(tags.prefix(2), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 10))
                            .foregroundColor(Color.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.bgMuted)
                            .clipShape(Capsule())
                    }
                }
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.textInactive)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Edit Profile Sheet

private struct EditProfileSheet: View {
    @Binding var name: String
    @Binding var icon: String
    var localAvatar: UIImage?
    let onSave: () -> Void
    let onCancel: () -> Void
    var onAvatarPicked: ((UIImage) -> Void)?
    var onAvatarRemoved: (() -> Void)?

    @State private var showPhotoPicker = false
    @State private var previewAvatar: UIImage?

    var body: some View {
        neboxNavigationContainer {
            Form {
                Section(header: Text("头像")) {
                    HStack {
                        Spacer()
                        VStack(spacing: 12) {
                            avatarPreview
                                .frame(width: 80, height: 80)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 1))

                            HStack(spacing: 16) {
                                Button("从相册选择") {
                                    showPhotoPicker = true
                                }
                                .font(.system(size: 14))

                                if previewAvatar != nil || localAvatar != nil {
                                    Button("移除", role: .destructive) {
                                        previewAvatar = nil
                                        onAvatarRemoved?()
                                    }
                                    .font(.system(size: 14))
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }

                Section(header: Text("个人资料")) {
                    TextField("昵称", text: $name)
                    TextField("头像链接 (可选)", text: $icon)
                }
            }
            .modifier(ScrollDismissKeyboardModifier())
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: onSave)
                }
            }
            .fullScreenCover(isPresented: $showPhotoPicker) {
                PhotoPicker { image in
                    previewAvatar = image
                    onAvatarPicked?(image)
                }
                .ignoresSafeArea()
            }
            .onAppear {
                previewAvatar = localAvatar
            }
        }
    }

    @ViewBuilder
    private var avatarPreview: some View {
        if let avatar = previewAvatar {
            Image(uiImage: avatar)
                .resizable()
                .scaledToFill()
        } else if !icon.isEmpty, let url = URL(string: icon) {
            WebImage(url: url)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: [.accent, .accentDark],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                Image(systemName: "person.fill")
                    .font(.system(size: 32))
                    .foregroundColor(.onAccent)
            }
        }
    }
}

// MARK: - Import Backup Sheet

private struct ImportBackupSheet: View {
    @EnvironmentObject var toastManager: ToastManager

    @Binding var importText: String
    @Binding var showFilePicker: Bool
    let onImport: () -> Void
    let onCancel: () -> Void

    var body: some View {
        neboxNavigationContainer {
            Form {
                Section(footer: Text("支持 JSON 格式的备份数据")) {
                    Button(action: pasteFromClipboard) {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }

                    Button { showFilePicker = true } label: {
                        Label("从文件导入", systemImage: "doc")
                    }
                }

                if !importText.isEmpty {
                    Section(header: Text("数据预览")) {
                        Text(importText.prefix(500) + (importText.count > 500 ? "..." : ""))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(10)
                    }
                }
            }
            .navigationTitle("导入备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
            .fileImporter(
                isPresented: $showFilePicker,
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
        }
    }

    private func pasteFromClipboard() {
        guard let str = UIPasteboard.general.string, !str.isEmpty else {
            toastManager.showToast(message: "剪贴板为空")
            return
        }
        importText = str
        onImport()
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        if case .success(let urls) = result, let url = urls.first {
            guard url.startAccessingSecurityScopedResource() else {
                toastManager.showToast(message: "无法访问文件")
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            if let data = try? Data(contentsOf: url),
               let str = String(data: data, encoding: .utf8), !str.isEmpty {
                importText = str
                onImport()
            } else {
                toastManager.showToast(message: "文件读取失败")
            }
        }
    }
}

// MARK: - Version Footer

private struct ProfileVersionFooter: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"
    }

    var body: some View {
        Text("Relay v\(version) (\(build))")
            .font(.system(size: 12))
            .relayWallpaperAwareForeground(.textTertiary, secondary: true)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
    }
}

// MARK: - API Settings View

struct ApiSettingsView: View {
    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(\.dismiss) var dismiss

    @State private var apiUrlInput: String = ""
    @State private var showResetConfirm = false
    @FocusState private var isUrlFieldFocused: Bool

    var body: some View {
        neboxNavigationContainer {
            Form {
                Section(header: Text("后端地址"), footer: Text("修改后将重新拉取数据")) {
                    HStack {
                        Image(systemName: "link")
                            .foregroundColor(.secondary)
                        TextField(ApiManager.defaultAPIURL, text: $apiUrlInput)
                            .focused($isUrlFieldFocused)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onSubmit { saveAndDismiss() }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        dismissKeyboard()
                        showResetConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("重置连接")
                            Spacer()
                        }
                    }
                } footer: {
                    Text("重置后将返回初始配置页")
                }
            }
            .neboxDismissKeyboardOnScroll()
            .navigationTitle("API 设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveAndDismiss() }
                        .disabled(apiUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                apiUrlInput = apiManager.apiUrl ?? ""
            }
            .confirmationDialog("确认重置连接？", isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button("重置", role: .destructive) {
                    apiManager.apiUrl = nil
                    boxModel.reset()
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这将清除已保存的 API 地址，返回初始配置页")
            }
        }
    }

    private func saveAndDismiss() {
        dismissKeyboard()
        let trimmed = ApiManager.normalizeHost(apiUrlInput)
        guard !trimmed.isEmpty else { return }
        appLog(.info, category: .ui, "[ApiSettings] save host: \(trimmed)")
        apiManager.apiUrl = trimmed
        boxModel.fetchData()
        toastManager.showToast(message: "API 地址已保存")
        dismiss()
    }

    private func dismissKeyboard() {
        isUrlFieldFocused = false
    }
}
