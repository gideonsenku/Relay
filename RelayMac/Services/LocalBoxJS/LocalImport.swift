//
//  LocalImport.swift
//  RelayMac
//
//  Moves a BoxJS's data (the one in the phone's proxy tool) into local BoxJS. The
//  other BoxJS is only read (`GET /query/…`): nothing there changes. Here, its data
//  becomes a backup named "从 <address> 导入" that is applied at once (BoxJS's own
//  restore); its own backups are copied alongside. Local data that already has
//  subscriptions or sessions is first kept as a backup of its own ("导入前的本机数据").
//
//  What moves is what BoxJS knows about: subscriptions, sessions, preferences, and
//  every key the subscribed apps declare. Keys a script keeps without declaring them
//  stay behind.
//
//  Foundation only: Tools/ScriptRuntimeTests compiles it with swiftc.
//

import Foundation

enum LocalImport {
    struct Summary: Equatable {
        var subscriptions = 0
        var apps = 0
        var keys = 0
        var sessions = 0
        /// The other BoxJS's backups copied here (ones already here are skipped).
        var backups = 0
        /// The backup holding what was imported.
        var backupID = ""
        /// The backup of the local data from before, when there was any.
        var previousBackupID: String?
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run(from address: String, into box: LocalBoxJS, transport: ScriptHTTPTransport,
                    now: Date = Date()) async throws -> Summary {
        let base = normalized(address)
        guard let host = URL(string: base)?.host(percentEncoded: false) else {
            throw Failure(description: "地址无效")
        }
        let remote = try await getObject(base + "/query/boxdata", transport: transport)
        guard remote["usercfgs"] != nil || remote["datas"] != nil else {
            throw Failure(description: "这个地址返回的不是 BoxJS 数据")
        }

        // The same shape BoxJS's own `/api/saveGlobalBak` stores.
        var content: [String: Any] = [
            "chavy_boxjs_userCfgs": remote["usercfgs"] ?? [String: Any](),
            "chavy_boxjs_sessions": remote["sessions"] ?? [Any](),
            "chavy_boxjs_cur_sessions": remote["curSessions"] ?? [String: Any](),
            "chavy_boxjs_app_subCaches": remote["appSubCaches"] ?? [String: Any](),
        ]
        let datas = remote["datas"] as? [String: Any] ?? [:]
        for (key, value) in datas where content[key] == nil {
            content[key] = value
        }

        var summary = Summary()
        summary.keys = datas.count
        summary.sessions = (remote["sessions"] as? [Any])?.count ?? 0
        summary.subscriptions = ((remote["usercfgs"] as? [String: Any])?["appsubs"] as? [Any])?.count ?? 0
        summary.apps = (remote["appSubCaches"] as? [String: Any])?.values.reduce(0) { total, cache in
            total + (((cache as? [String: Any])?["apps"] as? [Any])?.count ?? 0)
        } ?? 0

        let local = try await localObject(box, "GET", "/query/boxdata")
        let hadSubscriptions = !(((local["usercfgs"] as? [String: Any])?["appsubs"] as? [Any]) ?? []).isEmpty
        let hadSessions = !((local["sessions"] as? [Any]) ?? []).isEmpty
        if hadSubscriptions || hadSessions {
            let id = "relay-before-import-\(Int(now.timeIntervalSince1970 * 1000))"
            _ = try await localObject(box, "POST", "/api/saveGlobalBak", [
                "id": id, "name": "导入前的本机数据", "env": "Relay",
                "createTime": ISO8601DateFormatter().string(from: now), "tags": ["Relay"],
            ])
            summary.previousBackupID = id
        }

        // Its backups next, so the import is the newest entry.
        let existing = Set((local["globalbaks"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        for var backup in remote["globalbaks"] as? [[String: Any]] ?? [] {
            guard let id = backup["id"] as? String, !id.isEmpty, !existing.contains(id) else { continue }
            let path = "/query/baks/" + (id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)
            guard let data = try? await getObject(base + path, transport: transport), !data.isEmpty else { continue }
            backup["bak"] = data
            _ = try await localObject(box, "POST", "/api/impGlobalBak", backup)
            summary.backups += 1
        }

        let syscfgs = remote["syscfgs"] as? [String: Any] ?? [:]
        let env = syscfgs["env"] as? String ?? ""
        let id = "relay-import-\(Int(now.timeIntervalSince1970 * 1000))"
        summary.backupID = id
        let backup: [String: Any] = [
            "id": id,
            "name": "从 \(host) 导入",
            "env": env,
            "version": syscfgs["version"] as? String ?? "",
            "versionType": syscfgs["versionType"] as? String ?? "",
            "createTime": ISO8601DateFormatter().string(from: now),
            "tags": ["导入", env].filter { !$0.isEmpty },
            "bak": content,
        ]
        _ = try await localObject(box, "POST", "/api/impGlobalBak", backup)
        _ = try await localObject(box, "POST", "/api/revertGlobalBak", ["id": id])
        return summary
    }

    /// "http://host:9999/#/" → "http://host:9999" (as `ApiManager.normalizeHost`).
    static func normalized(_ address: String) -> String {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        while text.hasSuffix("/") { text.removeLast() }
        if !text.contains("://") { text = "http://" + text }
        return text
    }

    private static func getObject(_ address: String, transport: ScriptHTTPTransport) async throws -> [String: Any] {
        guard let url = URL(string: address) else { throw Failure(description: "地址无效") }
        let request = ScriptHTTPRequest(method: "GET", url: url, headers: ["Accept": "application/json"], body: nil,
                                        timeout: 30, followRedirects: true)
        let result: Result<ScriptHTTPResponse, Error> = await withCheckedContinuation { continuation in
            transport.send(request) { continuation.resume(returning: $0) }
        }
        let response: ScriptHTTPResponse
        switch result {
        case .success(let value): response = value
        case .failure(let error): throw Failure(description: "连不上 \(url.host(percentEncoded: false) ?? address)：\(error)")
        }
        guard (200..<300).contains(response.status) else {
            throw Failure(description: "BoxJS 返回 HTTP \(response.status)")
        }
        guard let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
            throw Failure(description: "返回的不是 BoxJS 数据，请检查地址")
        }
        return object
    }

    private static func localObject(_ box: LocalBoxJS, _ method: String, _ path: String, _ body: Any? = nil) async throws -> [String: Any] {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let response = await box.respond(method: method, path: path, headers: ["Content-Type": "application/json"], body: data)
        guard (200..<300).contains(response.status) else { throw Failure(description: response.text) }
        return ((try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]) ?? [:]
    }
}
