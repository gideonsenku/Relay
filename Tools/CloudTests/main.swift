//
//  main.swift
//  iCloud store tests: backups round-trip through the folder layout, settings merge
//  across devices by change time, and the upload plan. Run `Tools/CloudTests/run.sh`.
//

import Foundation

// MARK: - Minimal test runner

var failures = 0
var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("  ✗ \(message)  (\(URL(fileURLWithPath: "\(file)").lastPathComponent):\(line))")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, file: StaticString = #file, line: UInt = #line) {
    check(actual == expected, "\(message): expected \(expected), got \(actual)", file: file, line: line)
}

func suite(_ name: String, _ body: () throws -> Void) {
    print("• \(name)")
    do { try body() } catch { failures += 1; print("  ✗ threw \(error)") }
}

func temporaryStore() throws -> CloudStore {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return CloudStore(root: root)
}

func info(_ id: String, name: String = "备份", device: String = "phone", at seconds: TimeInterval = 0) -> CloudBackupInfo {
    CloudBackupInfo(id: id, name: name, createTime: "2026-11-29T08:00:00.000Z", env: "Surge", version: "0.19.0",
                    versionType: "beta", tags: ["Surge", "0.19.0", "beta"], deviceID: device, deviceName: "iPhone",
                    uploadedAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), contentBytes: 0)
}

let date = { (seconds: TimeInterval) in Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

// MARK: - Backups

suite("Backups round-trip") {
    let store = try temporaryStore()
    check(store.backups().isEmpty, "an empty container lists nothing")

    let content = Data(#"{"chavy_boxjs_userCfgs":{"theme":"auto"},"e2e_cookie":"cookie-A"}"#.utf8)
    try store.saveBackup(info("b1", name: "全局备份 1", at: 0), content: content)
    try store.saveBackup(info("b2", name: "全局备份 2", at: 60), content: Data("{}".utf8))

    let listed = store.backups()
    expectEqual(listed.map(\.id), ["b2", "b1"], "newest upload first")
    expectEqual(listed.last?.name, "全局备份 1", "name kept")
    expectEqual(listed.last?.contentBytes, content.count, "size recorded from the content")
    expectEqual(listed.last?.env, "Surge", "index fields kept")
    expectEqual(try store.backupContent("b1"), content, "content read back byte for byte")

    let entry = listed.last!.indexEntry
    expectEqual(entry["id"] as? String, "b1", "index entry keeps the id")
    expectEqual(entry["tags"] as? [String], ["Surge", "0.19.0", "beta"], "index entry keeps tags")
    check(entry["deviceID"] == nil && entry["bak"] == nil, "index entry carries only BoxJS fields")

    try store.renameBackup("b1", to: "改名")
    expectEqual(store.backups().last?.name, "改名", "rename updates the info")
    expectEqual(try store.backupContent("b1"), content, "rename leaves the content")

    try store.deleteBackup("b2")
    expectEqual(store.backups().map(\.id), ["b1"], "delete removes the backup")
    try store.deleteBackup("b2")
    check(true, "deleting a missing backup is not an error")

    do {
        _ = try store.backupContent("b2")
        check(false, "a deleted backup's content is gone")
    } catch {
        expectEqual(error.localizedDescription, "iCloud 中找不到这个备份", "missing content explains itself")
    }
}

suite("Incomplete or foreign entries are skipped") {
    let store = try temporaryStore()
    let backups = store.root.appendingPathComponent("Backups")
    // An upload interrupted before its info was written.
    try FileManager.default.createDirectory(at: backups.appendingPathComponent("half"), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: backups.appendingPathComponent("half/content.json"))
    // An info this version cannot read.
    try FileManager.default.createDirectory(at: backups.appendingPathComponent("odd"), withIntermediateDirectories: true)
    try Data(#"{"id":"odd"}"#.utf8).write(to: backups.appendingPathComponent("odd/info.json"))
    // A stray file.
    try Data("x".utf8).write(to: backups.appendingPathComponent("notes.txt"))
    try store.saveBackup(info("ok"), content: Data("{}".utf8))
    expectEqual(store.backups().map(\.id), ["ok"], "only complete, readable backups are listed")
}

suite("Names cannot leave their folder") {
    expectEqual(CloudStore.safeName("a/b"), "a_b", "slash replaced")
    expectEqual(CloudStore.safeName("../x"), "_.._x", "dot-dot defused")
    expectEqual(CloudStore.safeName(".hidden"), "_.hidden", "no hidden names")
    expectEqual(CloudStore.safeName(""), "_", "never empty")
    let store = try temporaryStore()
    try store.saveBackup(info("../escape"), content: Data("{}".utf8))
    check(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent("escape").path), "nothing written outside Backups")
    expectEqual(store.backups().map(\.id), ["../escape"], "the original id is kept in the info")
    expectEqual(try store.backupContent("../escape"), Data("{}".utf8), "and it reads back")
}

suite("Upload plan") {
    let cloud = [info("a"), info("b")]
    expectEqual(CloudBackupPlan.uploads(local: ["a", "c", "b", "d"], cloud: cloud), ["c", "d"], "only backups missing from iCloud, in order")
    expectEqual(CloudBackupPlan.uploads(local: ["c", "c"], cloud: []), ["c"], "duplicates uploaded once")
    expectEqual(CloudBackupPlan.uploads(local: [], cloud: cloud), [], "nothing local, nothing to upload")
}

// MARK: - Settings

suite("Settings documents") {
    let store = try temporaryStore()
    check(store.settingsDocuments().isEmpty, "no settings yet")
    let phone = CloudSettingsDocument(deviceID: "phone", deviceName: "iPhone", items: [
        "assistant.config": CloudSettingItem(modifiedAt: date(10), value: Data("phone".utf8)),
        "boxjs.apiUrl": CloudSettingItem(modifiedAt: date(5), value: Data("http://boxjs.com".utf8)),
    ])
    let pad = CloudSettingsDocument(deviceID: "pad", deviceName: "iPad", items: [
        "assistant.config": CloudSettingItem(modifiedAt: date(20), value: Data("pad".utf8)),
        "avatar": CloudSettingItem(modifiedAt: date(30), value: nil),
    ])
    try store.saveSettings(phone)
    try store.saveSettings(pad)
    let docs = store.settingsDocuments().sorted { $0.deviceID < $1.deviceID }
    expectEqual(docs, [pad, phone], "each device's document reads back")

    let config = CloudSettingsMerge.newest("assistant.config", in: docs)
    expectEqual(config?.deviceID, "pad", "the latest change wins")
    expectEqual(config?.item.value, Data("pad".utf8), "with its value")
    expectEqual(CloudSettingsMerge.newest("boxjs.apiUrl", in: docs)?.deviceID, "phone", "a key only one device has")
    check(CloudSettingsMerge.newest("missing", in: docs) == nil, "a key nobody set")
    let cleared = CloudSettingsMerge.newest("avatar", in: docs)
    check(cleared != nil && cleared?.item.value == nil, "a cleared value is still a change")

    try store.saveSettings(CloudSettingsDocument(deviceID: "phone", deviceName: "iPhone", items: [:]))
    expectEqual(store.settingsDocuments().count, 2, "saving again replaces the device's own document")

    try store.saveSettingsAttachment(Data([1, 2, 3]), named: "avatar.png", deviceID: "pad")
    expectEqual(try store.settingsAttachment(named: "avatar.png", deviceID: "pad"), Data([1, 2, 3]), "attachment round-trips")
    try store.saveSettingsAttachment(nil, named: "avatar.png", deviceID: "pad")
    check((try? store.settingsAttachment(named: "avatar.png", deviceID: "pad")) == nil, "a nil attachment removes it")
    expectEqual(store.settingsDocuments().count, 2, "attachments are not read as documents")
}

suite("Merge decisions") {
    let remote = CloudSettingItem(modifiedAt: date(20), value: Data("x".utf8))
    check(CloudSettingsMerge.shouldApply(remote, from: "pad", thisDevice: "phone", localModifiedAt: nil),
          "a setting never changed here takes the remote value")
    check(CloudSettingsMerge.shouldApply(remote, from: "pad", thisDevice: "phone", localModifiedAt: date(10)),
          "a newer remote change wins")
    check(!CloudSettingsMerge.shouldApply(remote, from: "pad", thisDevice: "phone", localModifiedAt: date(30)),
          "a newer local change is kept")
    check(!CloudSettingsMerge.shouldApply(remote, from: "pad", thisDevice: "phone", localModifiedAt: date(20)),
          "an equal time keeps the local value")
    check(!CloudSettingsMerge.shouldApply(remote, from: "phone", thisDevice: "phone", localModifiedAt: nil),
          "this device's own document is never applied back")

    let a = CloudSettingsDocument(deviceID: "a", deviceName: "A", items: ["k": CloudSettingItem(modifiedAt: date(5), value: Data("a".utf8))])
    let b = CloudSettingsDocument(deviceID: "b", deviceName: "B", items: ["k": CloudSettingItem(modifiedAt: date(5), value: Data("b".utf8))])
    expectEqual(CloudSettingsMerge.newest("k", in: [a, b])?.deviceID, "a", "a tie resolves the same way on every device")
    expectEqual(CloudSettingsMerge.newest("k", in: [b, a])?.deviceID, "a", "whatever the listing order")
}

print(failures == 0 ? "\nAll \(checks) checks passed." : "\n\(failures) of \(checks) checks failed.")
exit(failures == 0 ? 0 : 1)
