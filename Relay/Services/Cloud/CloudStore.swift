//
//  CloudStore.swift
//  Relay
//
//  What Relay keeps in iCloud, as plain files in the app's iCloud container:
//
//      Backups/<backup id>/content.json   the BoxJS backup data, as /query/baks/<id> returns it
//      Backups/<backup id>/info.json      its index entry, plus which device uploaded it and when
//      Settings/<device id>.json          one device's synced settings, each with its change time
//      Settings/<device id>-avatar.png    that device's avatar, when it set one
//
//  A backup keeps its BoxJS id, so the same backup on two devices is one entry here. Its
//  content is written once and its info last, so a listing never shows a half-written
//  backup. Each device writes only its own settings file and every device reads them all,
//  taking each setting from the file that changed it last: two devices never write the
//  same file, so there are no conflicting versions to resolve.
//
//  Foundation-only (covered by Tools/CloudTests). All file access is coordinated, which is
//  also what makes iCloud download an item that is not on this device yet.
//

import Foundation

// MARK: - Backups

/// A backup stored in iCloud: its BoxJS index entry and where it came from.
struct CloudBackupInfo: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var createTime: String?
    var env: String?
    var version: String?
    var versionType: String?
    var tags: [String]?
    /// The device that uploaded it.
    var deviceID: String
    var deviceName: String
    var uploadedAt: Date
    var contentBytes: Int

    /// The BoxJS index entry `/api/impGlobalBak` expects next to `bak`.
    var indexEntry: [String: Any] {
        var entry: [String: Any] = ["id": id, "name": name]
        if let createTime { entry["createTime"] = createTime }
        if let env { entry["env"] = env }
        if let version { entry["version"] = version }
        if let versionType { entry["versionType"] = versionType }
        if let tags { entry["tags"] = tags }
        return entry
    }
}

/// Which local BoxJS backups are missing from iCloud and should be uploaded.
enum CloudBackupPlan {
    static func uploads(local: [String], cloud: [CloudBackupInfo]) -> [String] {
        let stored = Set(cloud.map(\.id))
        var seen = Set<String>()
        return local.filter { !stored.contains($0) && seen.insert($0).inserted }
    }
}

// MARK: - Settings

/// One synced setting: its value and when the device that wrote it changed it.
struct CloudSettingItem: Codable, Equatable {
    var modifiedAt: Date
    /// The value; `nil` when the setting was cleared.
    var value: Data?
}

/// The settings one device publishes.
struct CloudSettingsDocument: Codable, Equatable {
    var deviceID: String
    var deviceName: String
    var items: [String: CloudSettingItem]
}

enum CloudSettingsMerge {
    /// The most recent value of `key` across every device's document.
    static func newest(_ key: String, in documents: [CloudSettingsDocument]) -> (item: CloudSettingItem, deviceID: String)? {
        documents
            .compactMap { doc in doc.items[key].map { (item: $0, deviceID: doc.deviceID) } }
            .max { lhs, rhs in
                // Ties go to the lower device id, so every device picks the same value.
                lhs.item.modifiedAt == rhs.item.modifiedAt ? lhs.deviceID > rhs.deviceID : lhs.item.modifiedAt < rhs.item.modifiedAt
            }
    }

    /// Whether another device's `remote` value should replace this device's, which was
    /// last changed at `localModifiedAt` (`nil`: never changed here).
    static func shouldApply(_ remote: CloudSettingItem, from deviceID: String, thisDevice: String,
                            localModifiedAt: Date?) -> Bool {
        guard deviceID != thisDevice else { return false }
        guard let localModifiedAt else { return true }
        return remote.modifiedAt > localModifiedAt
    }
}

// MARK: - Store

enum CloudStoreError: LocalizedError {
    case missing(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .missing(let what): return "iCloud 中找不到\(what)"
        case .unreadable(let what): return "无法读取 iCloud 中的\(what)"
        }
    }
}

/// Files in the iCloud container (or, for tests, any directory). Blocking: call it off
/// the main thread, since a read can wait for iCloud to download the item.
final class CloudStore {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    private var backupsFolder: URL { root.appendingPathComponent("Backups", isDirectory: true) }
    private var settingsFolder: URL { root.appendingPathComponent("Settings", isDirectory: true) }

    private func backupFolder(_ id: String) -> URL {
        backupsFolder.appendingPathComponent(Self.safeName(id), isDirectory: true)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: Backups

    /// Every complete backup, newest upload first. Entries that cannot be read are skipped.
    func backups() -> [CloudBackupInfo] {
        subfolders(of: backupsFolder)
            .compactMap { folder in
                let info = folder.appendingPathComponent("info.json")
                guard let data = try? read(info) else { return nil }
                return try? Self.decoder.decode(CloudBackupInfo.self, from: data)
            }
            .sorted { $0.uploadedAt > $1.uploadedAt }
    }

    func saveBackup(_ info: CloudBackupInfo, content: Data) throws {
        let folder = backupFolder(info.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var info = info
        info.contentBytes = content.count
        try write(content, to: folder.appendingPathComponent("content.json"))
        try write(Self.encoder.encode(info), to: folder.appendingPathComponent("info.json"))
    }

    func backupContent(_ id: String) throws -> Data {
        let url = backupFolder(id).appendingPathComponent("content.json")
        do {
            return try read(url)
        } catch {
            throw itemExists(url) ? CloudStoreError.unreadable("这个备份") : CloudStoreError.missing("这个备份")
        }
    }

    func renameBackup(_ id: String, to name: String) throws {
        let url = backupFolder(id).appendingPathComponent("info.json")
        guard let data = try? read(url) else { throw CloudStoreError.missing("这个备份") }
        var info = try Self.decoder.decode(CloudBackupInfo.self, from: data)
        guard info.name != name else { return }
        info.name = name
        try write(Self.encoder.encode(info), to: url)
    }

    func deleteBackup(_ id: String) throws {
        try remove(backupFolder(id))
    }

    // MARK: Settings

    /// Every device's settings, including this one's.
    func settingsDocuments() -> [CloudSettingsDocument] {
        files(in: settingsFolder, withExtension: "json").compactMap { url in
            guard let data = try? read(url) else { return nil }
            return try? Self.decoder.decode(CloudSettingsDocument.self, from: data)
        }
    }

    func saveSettings(_ document: CloudSettingsDocument) throws {
        try FileManager.default.createDirectory(at: settingsFolder, withIntermediateDirectories: true)
        try write(Self.encoder.encode(document), to: settingsFile(document.deviceID))
    }

    func settingsFile(_ deviceID: String) -> URL {
        settingsFolder.appendingPathComponent("\(Self.safeName(deviceID)).json")
    }

    /// A file next to a device's settings (such as its avatar).
    func saveSettingsAttachment(_ data: Data?, named name: String, deviceID: String) throws {
        let url = settingsAttachment(name, deviceID: deviceID)
        guard let data else { return try remove(url) }
        try FileManager.default.createDirectory(at: settingsFolder, withIntermediateDirectories: true)
        try write(data, to: url)
    }

    func settingsAttachment(named name: String, deviceID: String) throws -> Data {
        try read(settingsAttachment(name, deviceID: deviceID))
    }

    private func settingsAttachment(_ name: String, deviceID: String) -> URL {
        settingsFolder.appendingPathComponent("\(Self.safeName(deviceID))-\(Self.safeName(name))")
    }

    // MARK: Files

    /// A file or folder name that cannot leave its folder.
    static func safeName(_ raw: String) -> String {
        let cleaned = raw.map { "/\\:".contains($0) || $0.isNewline ? "_" : $0 }
        let name = String(cleaned).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name.hasPrefix(".") ? "_" + name : name
    }

    private func subfolders(of folder: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private func files(in folder: URL, withExtension ext: String) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return entries.filter { $0.pathExtension == ext }
    }

    /// Whether the item is here, or in iCloud waiting to be downloaded.
    private func itemExists(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    private func read(_ url: URL) throws -> Data {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CloudStoreError.missing(url.lastPathComponent))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private func write(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            result = Result { try data.write(to: url, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    private func remove(_ url: URL) throws {
        guard itemExists(url) else { return }
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { url in
            result = Result { try FileManager.default.removeItem(at: url) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }
}
