//
//  BackupSupport.swift
//  RelayMac
//
//  What the backup list and the backup page share: the content of a backup
//  (BoxJS lists only the index, the payload sits under its own key and comes
//  from `/query/baks/<id>`), its size, the display formats, and the restore,
//  export and new-backup flows.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Content and sizes

/// Loads backup payloads on demand and remembers their sizes, so the list can
/// show a 大小 column without keeping megabytes of JSON around. A backup's
/// content never changes under its id, so a size is fetched once per launch.
@MainActor
final class BackupContentStore: ObservableObject {
    static let shared = BackupContentStore()

    /// Compact JSON size in bytes; `nil` while unknown.
    @Published private(set) var sizes: [String: Int] = [:]
    /// Backups whose payload BoxJS no longer has (the key is empty).
    @Published private(set) var missing: Set<String> = []

    private var loading: Set<String> = []
    private var failed: Set<String> = []

    /// The payload, or `nil` when BoxJS has nothing stored under the id.
    func content(of id: String) async throws -> JSONValue? {
        let value: JSONValue = try await NetworkProvider.request(.loadGlobalBak(id: id))
        await record(value, for: id)
        return value.isNull ? nil : value
    }

    /// Fetches the sizes still unknown, one backup at a time.
    func loadSizes(for ids: [String]) async {
        for id in ids where sizes[id] == nil && !missing.contains(id) && !failed.contains(id) && !loading.contains(id) {
            if Task.isCancelled { return }
            loading.insert(id)
            do {
                _ = try await content(of: id)
            } catch {
                failed.insert(id)
                appLog(.error, category: .viewModel, "Failed to load backup \(id) for its size: \(error)")
            }
            loading.remove(id)
        }
    }

    private func record(_ value: JSONValue, for id: String) async {
        if value.isNull {
            missing.insert(id)
            return
        }
        let bytes = await Task.detached(priority: .utility) { value.compactJSONText.utf8.count }.value
        sizes[id] = bytes
        missing.remove(id)
        failed.remove(id)
    }
}

// MARK: - Formats

enum BackupFormat {
    static func date(of bak: GlobalBackup) -> Date? {
        guard let raw = bak.createTime, !raw.isEmpty else { return nil }
        return isoFractional.date(from: raw) ?? isoPlain.date(from: raw)
    }

    /// 「11月28日 21:04」; earlier years drop the time for the year.
    static func dateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return (sameYear ? shortDate : longDate).string(from: date)
    }

    /// Full date and time for the backup page.
    static func fullDateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        return fullDate.string(from: date)
    }

    /// The proxy tool the backup was taken on (Surge, Loon, …).
    static func environment(of bak: GlobalBackup) -> String? {
        bak.env?.nilIfEmpty ?? bak.tags?.first?.nilIfEmpty
    }

    /// 「0.19.25 beta」 from what `saveGlobalBak` records; older backups have none.
    static func version(of bak: GlobalBackup) -> String? {
        let tags = bak.tags ?? []
        guard let version = bak.version?.nilIfEmpty ?? (tags.count > 1 ? tags[1].nilIfEmpty : nil) else { return nil }
        let channel = bak.versionType?.nilIfEmpty ?? (tags.count > 2 ? tags[2].nilIfEmpty : nil)
        return [version, channel].compactMap { $0 }.joined(separator: " ")
    }

    static func sizeText(_ bytes: Int?) -> String {
        guard let bytes else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// 「12 个会话 · 5 个订阅 · 86 个数据键」 from a payload written by `saveGlobalBak`.
    static func summary(of content: JSONValue) -> String? {
        guard let object = content.objectValue else { return nil }
        func count(_ key: String) -> Int? {
            guard let value = object[key] else { return nil }
            let decoded = value.stringValue != nil ? value.decodedJSONText : value
            return decoded?.arrayValue?.count ?? decoded?.objectValue?.count
        }
        let boxKeys: Set<String> = [
            "chavy_boxjs_userCfgs", "chavy_boxjs_sessions", "chavy_boxjs_cur_sessions",
            "chavy_boxjs_app_subCaches", "chavy_boxjs_sysCfgs", "chavy_boxjs_sysApps",
        ]
        var parts: [String] = []
        if let sessions = count("chavy_boxjs_sessions") { parts.append("\(sessions) 个会话") }
        if let subs = count("chavy_boxjs_app_subCaches") { parts.append("\(subs) 个订阅") }
        parts.append("\(object.keys.filter { !boxKeys.contains($0) }.count) 个数据键")
        return parts.joined(separator: " · ")
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func formatter(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = template
        return f
    }
    private static let shortDate = formatter("M月d日 HH:mm")
    private static let longDate = formatter("yyyy年M月d日")
    private static let fullDate = formatter("yyyy年M月d日 HH:mm:ss")
}

// MARK: - Actions

@MainActor
enum BackupActions {
    /// Restores `bak`, first saving the current data as a new backup when asked.
    /// A failed safety backup stops the restore.
    static func restore(_ bak: GlobalBackup, backupFirst: Bool, boxModel: BoxJsViewModel, toast: ToastManager) async {
        toast.showLoading(message: backupFirst ? "正在备份当前数据…" : "正在恢复…")
        if backupFirst {
            let before = Set((boxModel.boxData.globalbaks ?? []).map(\.id))
            await boxModel.saveGlobalBak(name: "恢复「\(bak.name)」前")
            let after = Set((boxModel.boxData.globalbaks ?? []).map(\.id))
            guard !after.subtracting(before).isEmpty else {
                toast.hideLoading()
                toast.showToast(message: "没能备份当前数据，已取消恢复")
                return
            }
            toast.showLoading(message: "正在恢复…")
        }
        await boxModel.revertGlobalBak(id: bak.id)
        toast.hideLoading()
        toast.showToast(message: "已恢复「\(bak.name)」")
    }

    /// Writes the payload as pretty JSON, the same format 导入 JSON… reads back.
    static func export(_ bak: GlobalBackup, content: JSONValue?, toast: ToastManager) async {
        var payload = content
        if payload == nil {
            toast.showLoading(message: "正在读取备份…")
            payload = try? await BackupContentStore.shared.content(of: bak.id)
            toast.hideLoading()
        }
        guard let payload else {
            toast.showToast(message: "BoxJS 里没有这个备份的内容")
            return
        }
        let text = await Task.detached(priority: .userInitiated) { payload.prettyJSONText }.value
        save(text, suggestedName: "\(bak.name).json", toast: toast)
    }

    static func save(_ text: String, suggestedName: String, toast: ToastManager) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            toast.showToast(message: "已导出")
        } catch {
            toast.showToast(message: "导出失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - Dialogs

extension View {
    /// 用「…」覆盖当前数据？ with the safe choice (back up first) as the default.
    func backupRestoreDialog(_ target: Binding<GlobalBackup?>, boxModel: BoxJsViewModel, toast: ToastManager) -> some View {
        confirmationDialog(
            "用「\(target.wrappedValue?.name ?? "")」覆盖当前数据？",
            isPresented: Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: target.wrappedValue
        ) { bak in
            Button("先备份当前数据，再恢复") {
                Task { await BackupActions.restore(bak, backupFirst: true, boxModel: boxModel, toast: toast) }
            }
            .keyboardShortcut(.defaultAction)
            Button("直接恢复", role: .destructive) {
                Task { await BackupActions.restore(bak, backupFirst: false, boxModel: boxModel, toast: toast) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("BoxJS 里的会话、设置、订阅和应用数据会换成这个备份里的内容。")
        }
    }

    /// Asks for an optional name, then creates the backup.
    func newBackupAlert(isPresented: Binding<Bool>, name: Binding<String>, boxModel: BoxJsViewModel, toast: ToastManager) -> some View {
        alert("新建备份", isPresented: isPresented) {
            TextField("备份名称（可选）", text: name)
            Button("创建") {
                let trimmed = name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                name.wrappedValue = ""
                Task { @MainActor in
                    let before = boxModel.boxData.globalbaks?.count ?? 0
                    await boxModel.saveGlobalBak(name: trimmed.isEmpty ? nil : trimmed)
                    if (boxModel.boxData.globalbaks?.count ?? 0) > before {
                        toast.showToast(message: "已创建备份")
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            Button("取消", role: .cancel) { name.wrappedValue = "" }
        } message: {
            Text("保存 BoxJS 当前的会话、设置、订阅和应用数据。")
        }
    }
}
