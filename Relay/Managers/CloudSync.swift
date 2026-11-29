//
//  CloudSync.swift
//  Relay
//
//  iCloud for Relay: BoxJS backups kept in iCloud, and Relay's own settings synced
//  between the user's devices. The files and merge rules are in `CloudStore`; this
//  decides when to read and write them.
//
//  - Backups: each BoxJS global backup is copied to iCloud under its own id, whether it
//    was made in Relay, the web UI or by the assistant. iCloud is an archive, not a
//    mirror: deleting a backup in BoxJS leaves its iCloud copy, and an iCloud copy is
//    only removed from the iCloud page. A device can import any of them into its own
//    BoxJS (keeping the id, so it is the same backup there) or restore from it.
//  - Settings: the assistant's configuration and tool permissions, the profile avatar
//    and the BoxJS address. Each change is stamped with its time; the latest change on
//    any device wins. The address is only offered when a new device sets up, never
//    applied over one already in use, since devices may reach BoxJS differently.
//    API keys go through iCloud Keychain (`KeychainStore`), not these files.
//
//  Reading what is in iCloud never needs the switches, so a new device can offer to
//  restore before anything is turned on; writing does.
//

import Combine
import Foundation
import UIKit

@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()

    enum Availability: Equatable {
        case checking
        case available
        /// Not signed in to iCloud, iCloud Drive off for Relay, or no iCloud entitlement.
        case unavailable
    }

    @Published private(set) var availability: Availability = .checking
    /// The backups in iCloud from every device, newest upload first.
    @Published private(set) var cloudBackups: [CloudBackupInfo] = []
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSynced: Date?
    @Published private(set) var lastError: String?
    /// Bumped when an avatar from another device replaced this one's.
    @Published private(set) var avatarRevision = 0

    /// Copy every BoxJS backup to iCloud.
    @Published var backupsEnabled: Bool {
        didSet {
            guard backupsEnabled != oldValue else { return }
            UserDefaults.standard.set(backupsEnabled, forKey: Keys.backups)
            switchesChanged()
        }
    }

    /// Sync Relay's settings between devices.
    @Published var settingsEnabled: Bool {
        didSet {
            guard settingsEnabled != oldValue else { return }
            UserDefaults.standard.set(settingsEnabled, forKey: Keys.settings)
            applyKeychainMode()
            switchesChanged()
        }
    }

    /// With the settings, the assistant's API keys through iCloud Keychain.
    @Published var apiKeysEnabled: Bool {
        didSet {
            guard apiKeysEnabled != oldValue else { return }
            UserDefaults.standard.set(apiKeysEnabled, forKey: Keys.apiKeys)
            applyKeychainMode()
        }
    }

    let deviceID: String
    private let deviceName = UIDevice.current.name

    private var store: CloudStore?
    private weak var boxModel: BoxJsViewModel?
    private var cancellables: Set<AnyCancellable> = []
    private var containerTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var pendingRefresh = false
    private var scheduledRefresh: Task<Void, Never>?
    private var query: NSMetadataQuery?
    private var queryObservers: [NSObjectProtocol] = []
    /// Set while another device's value is being applied, so it is not taken for a local change.
    private var applyingRemote = false
    /// When each setting last changed on this device (or took another device's value).
    private var localModified: [String: Date]

    private enum Keys {
        static let backups = "cloud.backupsEnabled"
        static let settings = "cloud.settingsEnabled"
        static let apiKeys = "cloud.apiKeysEnabled"
        static let deviceID = "cloud.deviceID"
        static let lastSynced = "cloud.lastSynced"
        static let localModified = "cloud.localModified"
        static let publishedAvatar = "cloud.publishedAvatarAt"
        /// A folder used instead of the iCloud container (end-to-end tests).
        static let directoryOverride = "RelayCloudDirectory"
    }

    /// The synced settings.
    private enum Setting {
        static let config = "assistant.config"
        static let permissions = "assistant.permissions"
        static let avatar = "avatar"
        static let apiURL = "boxjs.apiUrl"
        static let applied = [config, permissions, avatar]
        static let avatarFile = "avatar.png"
    }

    private init() {
        let defaults = UserDefaults.standard
        backupsEnabled = defaults.bool(forKey: Keys.backups)
        settingsEnabled = defaults.bool(forKey: Keys.settings)
        apiKeysEnabled = defaults.object(forKey: Keys.apiKeys) as? Bool ?? true
        if let id = defaults.string(forKey: Keys.deviceID) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Keys.deviceID)
        }
        localModified = defaults.dictionary(forKey: Keys.localModified) as? [String: Date] ?? [:]
        lastSynced = defaults.object(forKey: Keys.lastSynced) as? Date
    }

    // MARK: - Lifecycle

    func start(boxModel: BoxJsViewModel) {
        guard self.boxModel == nil else { return }
        self.boxModel = boxModel
        observe(boxModel)
        if containerTask == nil {
            resolveContainer()
        } else {
            scheduleRefresh(after: 0)
        }
    }

    /// Waits until it is known whether iCloud is available.
    func ready() async {
        if containerTask == nil { resolveContainer() }
        await containerTask?.value
    }

    private func resolveContainer() {
        containerTask = Task {
            let root = await Task.detached(priority: .utility) { () -> URL? in
                if let path = UserDefaults.standard.string(forKey: Keys.directoryOverride), !path.isEmpty {
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    return url
                }
                // Blocks while iCloud sets the container up, so never on the main thread.
                return FileManager.default.url(forUbiquityContainerIdentifier: nil)
            }.value
            store = root.map(CloudStore.init)
            availability = root == nil ? .unavailable : .available
            appLog(.info, category: .app, "[iCloud] \(root == nil ? "unavailable" : "available")")
            updateMetadataQuery()
            await refresh()
        }
    }

    private func observe(_ boxModel: BoxJsViewModel) {
        let settings = AssistantSettings.shared
        settings.$config.dropFirst().removeDuplicates()
            .sink { [weak self] _ in self?.localChange(Setting.config) }
            .store(in: &cancellables)
        settings.$toolPermissions.dropFirst().removeDuplicates()
            .sink { [weak self] _ in self?.localChange(Setting.permissions) }
            .store(in: &cancellables)
        ApiManager.shared.$apiUrl.dropFirst().removeDuplicates()
            .sink { [weak self] _ in self?.localChange(Setting.apiURL) }
            .store(in: &cancellables)

        // A backup made anywhere (Relay, the web UI, the assistant) or renamed here.
        boxModel.$boxData
            .map { ($0.globalbaks ?? []).map { "\($0.id)\u{1F}\($0.name)" } }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.backupsEnabled else { return }
                self.scheduleRefresh()
            }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        center.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.scheduleRefresh(after: 0) }
            .store(in: &cancellables)
        center.publisher(for: .NSUbiquityIdentityDidChange)
            .sink { [weak self] _ in self?.resolveContainer() }
            .store(in: &cancellables)
    }

    /// Watches the container for changes other devices make, while anything syncs.
    private func updateMetadataQuery() {
        query?.stop()
        for observer in queryObservers { NotificationCenter.default.removeObserver(observer) }
        queryObservers = []
        query = nil
        let overridden = UserDefaults.standard.string(forKey: Keys.directoryOverride)?.isEmpty == false
        guard store != nil, !overridden, backupsEnabled || settingsEnabled else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            queryObservers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleRefresh() }
            })
        }
        query.start()
        self.query = query
    }

    private func switchesChanged() {
        updateMetadataQuery()
        if backupsEnabled || settingsEnabled { scheduleRefresh(after: 0) }
    }

    // MARK: - Refresh

    /// Coalesces bursts (a query update per file, several data changes) into one refresh.
    func scheduleRefresh(after delay: TimeInterval = 1) {
        scheduledRefresh?.cancel()
        scheduledRefresh = Task {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    /// Reads iCloud, applies other devices' settings, then writes what is missing there.
    /// Runs one at a time; a call during a run waits for a run that includes it.
    func refresh() async {
        pendingRefresh = true
        if let running = refreshTask {
            await running.value
            return
        }
        let task = Task {
            while pendingRefresh {
                pendingRefresh = false
                await performRefresh()
            }
            // Cleared here, in the same step as the last check, so a call arriving later
            // starts a new run instead of waiting on this finished one.
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard store != nil else { return }
        isSyncing = true
        var problem: String?
        if settingsEnabled {
            do { try await syncSettings() } catch { problem = error.localizedDescription }
            if apiKeysEnabled { AssistantSettings.shared.reloadAPIKeys() }
        }
        if backupsEnabled {
            do { try await uploadBackups() } catch { problem = problem ?? error.localizedDescription }
        }
        if let backups = try? await io({ $0.backups() }), backups != cloudBackups {
            cloudBackups = backups
        }
        if backupsEnabled || settingsEnabled {
            lastError = problem
            if problem == nil {
                lastSynced = Date()
                UserDefaults.standard.set(lastSynced, forKey: Keys.lastSynced)
            }
        }
        isSyncing = false
    }

    /// Runs file work off the main thread: a read can wait for iCloud to download.
    private func io<T>(_ work: @escaping (CloudStore) throws -> T) async throws -> T {
        guard let store else { throw CloudStoreError.missing("Relay 的数据") }
        return try await Task.detached(priority: .utility) { try work(store) }.value
    }

    // MARK: - Backups

    private func uploadBackups() async throws {
        guard let boxModel, boxModel.isDataLoaded else { return }
        let local = boxModel.boxData.globalbaks ?? []
        let cloud = try await io { $0.backups() }
        var firstError: Error?

        // A rename travels from the device that uploaded the backup, so two devices that
        // named it differently do not keep overwriting each other.
        for backup in local {
            guard let stored = cloud.first(where: { $0.id == backup.id }),
                  stored.deviceID == deviceID, stored.name != backup.name else { continue }
            let id = backup.id, name = backup.name
            do { try await io { try $0.renameBackup(id, to: name) } } catch { firstError = firstError ?? error }
        }

        for id in CloudBackupPlan.uploads(local: local.map(\.id), cloud: cloud) {
            guard let backup = local.first(where: { $0.id == id }) else { continue }
            do {
                let content: JSONValue = try await NetworkProvider.request(.loadGlobalBak(id: id))
                // BoxJS lost this backup's content; there is nothing to keep.
                guard !content.isNull else { continue }
                let data = Data(content.compactJSONText.utf8)
                let info = CloudBackupInfo(
                    id: backup.id, name: backup.name, createTime: backup.createTime, env: backup.env,
                    version: backup.version, versionType: backup.versionType, tags: backup.tags,
                    deviceID: deviceID, deviceName: deviceName, uploadedAt: Date(), contentBytes: data.count)
                try await io { try $0.saveBackup(info, content: data) }
                appLog(.info, category: .app, "[iCloud] uploaded backup \(id)")
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Whether this device's BoxJS already has the backup.
    func isLocal(_ backup: CloudBackupInfo) -> Bool {
        boxModel?.boxData.globalbaks?.contains { $0.id == backup.id } ?? false
    }

    /// Backups in iCloud that this device's BoxJS does not have.
    var restorableCount: Int {
        cloudBackups.filter { !isLocal($0) }.count
    }

    /// Adds the backup to this device's BoxJS under its own id.
    func importBackup(_ backup: CloudBackupInfo) async throws {
        guard let boxModel else { return }
        guard !isLocal(backup) else { return }
        let id = backup.id
        let data = try await io { try $0.backupContent(id) }
        var payload = backup.indexEntry
        payload["bak"] = try JSONValue.parse(data).foundationObject
        let boxData: BoxDataResp = try await NetworkProvider.request(.impGlobalBak(bak: payload))
        boxModel.boxData = boxData
    }

    /// Imports the backup if needed, then restores BoxJS to it.
    func restoreBackup(_ backup: CloudBackupInfo) async throws {
        guard let boxModel else { return }
        try await importBackup(backup)
        let boxData: BoxDataResp = try await NetworkProvider.request(.revertGlobalBak(id: backup.id))
        boxModel.boxData = boxData
    }

    /// Removes the iCloud copy. BoxJS keeps its own.
    func deleteBackup(_ backup: CloudBackupInfo) async throws {
        let id = backup.id
        try await io { try $0.deleteBackup(id) }
        cloudBackups.removeAll { $0.id == id }
    }

    // MARK: - Settings

    private func localChange(_ key: String) {
        guard !applyingRemote else { return }
        markModified(key, at: Date())
        if settingsEnabled { scheduleRefresh() }
    }

    /// The profile avatar was picked or removed on this device.
    func avatarChanged() {
        localChange(Setting.avatar)
    }

    private func markModified(_ key: String, at date: Date) {
        localModified[key] = date
        UserDefaults.standard.set(localModified, forKey: Keys.localModified)
    }

    private func syncSettings() async throws {
        let documents = try await io { $0.settingsDocuments() }
        for key in Setting.applied {
            guard let newest = CloudSettingsMerge.newest(key, in: documents),
                  CloudSettingsMerge.shouldApply(newest.item, from: newest.deviceID, thisDevice: deviceID,
                                                 localModifiedAt: localModified[key]) else { continue }
            do {
                try await apply(key, newest.item, from: newest.deviceID)
                markModified(key, at: newest.item.modifiedAt)
                appLog(.info, category: .app, "[iCloud] applied \(key) from another device")
            } catch {
                appLog(.warning, category: .app, "[iCloud] could not apply \(key): \(error.localizedDescription)")
            }
        }
        try await publishSettings(replacing: documents.first { $0.deviceID == deviceID })
    }

    private func apply(_ key: String, _ item: CloudSettingItem, from device: String) async throws {
        switch key {
        case Setting.config:
            guard let data = item.value else { return }
            let config = try JSONDecoder().decode(AssistantConfig.self, from: data)
            applyingRemote = true
            AssistantSettings.shared.applySynced(config: config)
            applyingRemote = false
        case Setting.permissions:
            guard let data = item.value else { return }
            let permissions = try JSONDecoder().decode([String: AssistantToolGrant].self, from: data)
            applyingRemote = true
            AssistantSettings.shared.applySynced(permissions: permissions)
            applyingRemote = false
        case Setting.avatar:
            // The avatar is reported by `avatarChanged()`, not observed, so no flag here.
            if item.value == nil {
                guard AvatarStorage.exists else { return }
                AvatarStorage.delete()
            } else {
                let image = try await io { try $0.settingsAttachment(named: Setting.avatarFile, deviceID: device) }
                guard AvatarStorage.save(data: image) else { throw CloudStoreError.unreadable("头像") }
            }
            avatarRevision += 1
        default:
            break
        }
    }

    /// Writes this device's settings, when they differ from what iCloud has for it.
    private func publishSettings(replacing current: CloudSettingsDocument?) async throws {
        // Never changed here: the oldest possible time, so any real change elsewhere wins.
        let unchanged = Date(timeIntervalSince1970: 0)
        let settings = AssistantSettings.shared
        let avatar = AvatarStorage.data
        let values: [String: Data?] = [
            Setting.config: try? JSONEncoder().encode(settings.config),
            Setting.permissions: try? JSONEncoder().encode(settings.toolPermissions),
            Setting.apiURL: ApiManager.shared.apiUrl.map { Data($0.utf8) },
            Setting.avatar: avatar == nil ? nil : Data(Setting.avatarFile.utf8),
        ]
        var items: [String: CloudSettingItem] = [:]
        for (key, value) in values {
            items[key] = CloudSettingItem(modifiedAt: localModified[key] ?? unchanged, value: value)
        }
        let document = CloudSettingsDocument(deviceID: deviceID, deviceName: deviceName, items: items)

        // The image goes up once per change, not with every settings write.
        let avatarStamp = items[Setting.avatar]?.modifiedAt
        let publishedStamp = UserDefaults.standard.object(forKey: Keys.publishedAvatar) as? Date
        let avatarChanged = publishedStamp == nil || publishedStamp != avatarStamp
        guard document != current || avatarChanged else { return }
        let id = deviceID
        try await io { store in
            if avatarChanged {
                try store.saveSettingsAttachment(avatar, named: Setting.avatarFile, deviceID: id)
            }
            try store.saveSettings(document)
        }
        UserDefaults.standard.set(avatarStamp, forKey: Keys.publishedAvatar)
    }

    /// The BoxJS address the user's other devices use, for setting up this one.
    func suggestedAPIURL() async -> String? {
        await ready()
        guard store != nil,
              let documents = try? await io({ $0.settingsDocuments() }),
              let data = CloudSettingsMerge.newest(Setting.apiURL, in: documents)?.item.value else { return nil }
        let url = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    // MARK: - Keychain

    private func applyKeychainMode() {
        KeychainStore.migrate(synchronizes: settingsEnabled && apiKeysEnabled,
                              accounts: AssistantSettings.keychainAccounts)
        AssistantSettings.shared.reloadAPIKeys()
    }

    // MARK: - Summary

    /// One line for the Profile entry.
    var summary: String {
        switch availability {
        case .checking:
            return "正在检查 iCloud…"
        case .unavailable:
            return "未登录 iCloud 或未开启 iCloud 云盘"
        case .available:
            if backupsEnabled || settingsEnabled {
                guard let lastSynced else { return "已开启" }
                return "已开启 · \(Self.relative(lastSynced))同步"
            }
            let restorable = restorableCount
            return restorable > 0 ? "iCloud 中有 \(restorable) 个备份可以恢复" : "备份与设置存到 iCloud"
        }
    }

    static func relative(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return "刚刚" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
