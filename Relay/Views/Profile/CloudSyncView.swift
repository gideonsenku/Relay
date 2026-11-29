//
//  CloudSyncView.swift
//  Relay
//
//  The iCloud page: what syncs, and the backups in iCloud from every device, which
//  can be imported into this device's BoxJS or restored from.
//

import SwiftUI

struct CloudSyncView: View {
    @ObservedObject private var cloud = CloudSync.shared
    @EnvironmentObject private var boxModel: BoxJsViewModel
    @EnvironmentObject private var toastManager: ToastManager

    @State private var selected: CloudBackupInfo?
    @State private var confirmRestore: CloudBackupInfo?
    @State private var confirmDelete: CloudBackupInfo?

    private var available: Bool { cloud.availability == .available }

    var body: some View {
        Form {
            statusSection

            Section {
                Toggle("自动备份到 iCloud", isOn: $cloud.backupsEnabled)
                    .disabled(!available)
                    .accessibilityIdentifier("cloud.backups")
            } header: {
                Text("备份")
            } footer: {
                Text("BoxJS 中的每个备份（包括网页端和 AI 助手创建的）都会在 iCloud 存一份，换设备或重装代理工具后可以恢复；在本机删除备份不会删除 iCloud 中的副本。备份含 Cookie、Token 等数据，与你的其他 iCloud 云盘文件一样加密保存。")
            }

            Section {
                Toggle("同步 Relay 设置", isOn: $cloud.settingsEnabled)
                    .disabled(!available)
                    .accessibilityIdentifier("cloud.settings")
                Toggle("包括 AI 助手的 API Key", isOn: $cloud.apiKeysEnabled)
                    .disabled(!available || !cloud.settingsEnabled)
                    .accessibilityIdentifier("cloud.apiKeys")
            } header: {
                Text("设置")
            } footer: {
                Text("同步 AI 助手的配置与工具权限、头像，新设备首次连接时自动填入 BoxJS 地址；多台设备都改过时以最后一次为准。API Key 通过 iCloud 钥匙串端到端加密同步，关闭后本机保留一份，其他设备不受影响。")
            }

            if available {
                backupsSection
            }
        }
        .navigationTitle("iCloud 同步")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await cloud.refresh() }
        .task { await cloud.refresh() }
        .confirmationDialog(selected?.name ?? "", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), titleVisibility: .visible, presenting: selected) { backup in
            if !cloud.isLocal(backup) {
                Button("导入到本机 BoxJS") { run("已导入") { try await cloud.importBackup(backup) } }
            }
            Button("恢复到这个备份") { confirmRestore = backup }
            Button("删除 iCloud 中的副本", role: .destructive) { confirmDelete = backup }
        } message: { backup in
            Text(cloud.isLocal(backup) ? "本机 BoxJS 中已有这个备份" : "本机 BoxJS 中还没有这个备份")
        }
        .alert("恢复到「\(confirmRestore?.name ?? "")」？", isPresented: Binding(
            get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } }
        ), presenting: confirmRestore) { backup in
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) { run("已恢复备份") { try await cloud.restoreBackup(backup) } }
        } message: { _ in
            Text("BoxJS 中的当前数据会被这个备份覆盖。")
        }
        .alert("删除 iCloud 中的「\(confirmDelete?.name ?? "")」？", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }
        ), presenting: confirmDelete) { backup in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { run("已从 iCloud 删除") { try await cloud.deleteBackup(backup) } }
        } message: { _ in
            Text("只删除 iCloud 中的副本，各设备 BoxJS 里的备份不受影响。")
        }
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: statusIcon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(statusColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.system(size: 15, weight: .semibold))
                    Text(statusDetail)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if cloud.isSyncing {
                    ProgressView()
                } else if available && (cloud.backupsEnabled || cloud.settingsEnabled) {
                    Button("立即同步") { Task { await cloud.refresh() } }
                        .font(.system(size: 14, weight: .medium))
                        .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 4)
        } footer: {
            if let error = cloud.lastError {
                Text(error).foregroundColor(.accentRed)
            }
        }
    }

    private var backupsSection: some View {
        Section {
            if cloud.cloudBackups.isEmpty {
                Text(cloud.backupsEnabled ? "还没有备份。在「我的」页面创建备份后会自动存到这里。" : "iCloud 中还没有备份。")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
            } else {
                ForEach(cloud.cloudBackups) { backup in
                    Button { selected = backup } label: {
                        CloudBackupRow(backup: backup, isLocal: cloud.isLocal(backup),
                                       isThisDevice: backup.deviceID == cloud.deviceID)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloud.backup.\(backup.id)")
                }
            }
        } header: {
            Text(cloud.cloudBackups.isEmpty ? "iCloud 中的备份" : "iCloud 中的备份 · \(cloud.cloudBackups.count) 个")
        } footer: {
            if cloud.restorableCount > 0 {
                Text("点按备份可以导入到本机 BoxJS 或直接恢复。")
            }
        }
    }

    // MARK: - Status

    private var statusIcon: String {
        switch cloud.availability {
        case .checking: return "icloud"
        case .unavailable: return "icloud.slash"
        case .available: return cloud.backupsEnabled || cloud.settingsEnabled ? "checkmark.icloud" : "icloud"
        }
    }

    private var statusColor: Color {
        switch cloud.availability {
        case .unavailable: return .secondary
        default: return .accent
        }
    }

    private var statusTitle: String {
        switch cloud.availability {
        case .checking: return "正在检查 iCloud…"
        case .unavailable: return "iCloud 不可用"
        case .available: return cloud.backupsEnabled || cloud.settingsEnabled ? "iCloud 同步已开启" : "iCloud 同步未开启"
        }
    }

    private var statusDetail: String {
        switch cloud.availability {
        case .checking:
            return "请稍候"
        case .unavailable:
            return "请在系统「设置」中登录 Apple 账户，并为 Relay 打开 iCloud 云盘。"
        case .available:
            if cloud.isSyncing { return "正在同步…" }
            if let last = cloud.lastSynced, cloud.backupsEnabled || cloud.settingsEnabled {
                return "上次同步：\(CloudSync.relative(last))"
            }
            return "数据存在你自己的 iCloud 中，Relay 没有服务器。"
        }
    }

    private func run(_ success: String, _ work: @escaping () async throws -> Void) {
        toastManager.showLoading(message: "正在处理…")
        Task {
            do {
                try await work()
                toastManager.hideLoading()
                toastManager.showToast(message: success)
            } catch {
                toastManager.hideLoading()
                toastManager.showToast(message: error.localizedDescription)
            }
        }
    }
}

private struct CloudBackupRow: View {
    let backup: CloudBackupInfo
    let isLocal: Bool
    let isThisDevice: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 14))
                .foregroundColor(.accent)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                Text(backup.name)
                    .font(.system(size: 15))
                    .foregroundColor(.textPrimary)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if isLocal {
                Text("本机已有")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
            } else {
                Text("可恢复")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.accent)
            }
        }
        .contentShape(Rectangle())
    }

    private var detail: String {
        var parts: [String] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        let sameYear = Calendar.current.isDate(backup.uploadedAt, equalTo: Date(), toGranularity: .year)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd HH:mm" : "yyyyMMMd")
        parts.append(formatter.string(from: backup.uploadedAt))
        parts.append(isThisDevice ? "本机" : "来自 \(backup.deviceName)")
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(backup.contentBytes), countStyle: .file))
        return parts.joined(separator: " · ")
    }
}
