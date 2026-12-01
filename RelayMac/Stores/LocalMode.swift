//
//  LocalMode.swift
//  RelayMac
//
//  The two places Relay's data can come from: a BoxJS in a proxy tool (an address),
//  or BoxJS inside the app (`ApiManager.localURL`, answered by `LocalMode`). Requests
//  reach the local one through `NetworkProvider.localBackend`, so everything above
//  the network layer is the same in both.
//
//  Local data lives in Application Support/Relay/Local/store.sqlite (DEBUG:
//  `-RelayLocalDirectory <dir>`).
//

import Foundation

final class LocalMode: BoxJSLocalBackend, @unchecked Sendable {
    static let shared = LocalMode()

    let directory: URL
    private let lock = NSLock()
    private var opened: Result<LocalBoxJS, Error>?

    private init() {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "RelayLocalDirectory"), !path.isEmpty {
            directory = URL(fileURLWithPath: path, isDirectory: true)
            return
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = support.appendingPathComponent("Relay/Local", isDirectory: true)
    }

    /// Opened on first use: a Mac that never switches to local mode never creates the store.
    var box: Result<LocalBoxJS, Error> {
        lock.withLock {
            if let opened { return opened }
            let result = Self.open(directory)
            opened = result
            return result
        }
    }

    var store: SQLiteScriptStore? {
        guard case .success(let box) = box else { return nil }
        return box.store as? SQLiteScriptStore
    }

    /// The BoxJS version bundled in the app.
    static let bundledVersion: String = {
        guard let url = Bundle.main.url(forResource: "chavy.boxjs", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let range = source.range(of: #"\$\.version = '([^']+)'"#, options: .regularExpression) else { return "" }
        return source[range].components(separatedBy: "'").dropFirst().first ?? ""
    }()

    private static func open(_ directory: URL) -> Result<LocalBoxJS, Error> {
        guard let url = Bundle.main.url(forResource: "chavy.boxjs", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return .failure(LocalImport.Failure(description: "应用里缺少 BoxJS"))
        }
        do {
            let store = try SQLiteScriptStore(fileURL: directory.appendingPathComponent("store.sqlite"))
            let box = LocalBoxJS(backendSource: source, store: store, transport: URLSessionScriptTransport.shared)
            box.log = { appLog(.info, category: .app, "[本机] \($0)") }
            box.notify = { note in
                appLog(.info, category: .app, "[本机] 通知：\([note.title, note.subtitle, note.body].filter { !$0.isEmpty }.joined(separator: " · "))")
                Task { @MainActor in ScriptNotifier.shared.post(note) }
            }
            appLog(.info, category: .app, "[本机] 数据在 \(directory.path)")
            return .success(box)
        } catch {
            appLog(.error, category: .app, "[本机] 打不开数据：\(error)")
            return .failure(error)
        }
    }

    // MARK: BoxJSLocalBackend

    func handles(baseURL: String) -> Bool {
        baseURL == ApiManager.localURL
    }

    func respond(to request: URLRequest) async -> (status: Int, body: Data) {
        let box: LocalBoxJS
        switch self.box {
        case .success(let value): box = value
        case .failure(let error): return (500, Data("本机数据打不开：\(error)".utf8))
        }
        guard let url = request.url else { return (400, Data("请求地址无效".utf8)) }
        // As Surge hands BoxJS the URL: still percent-encoded.
        var path = url.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if let query = url.query(percentEncoded: true) { path += "?" + query }
        let response = await box.respond(method: request.httpMethod ?? "GET", path: path,
                                         headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody)
        return (response.status, response.body)
    }
}

// MARK: - Switching

@MainActor
enum DataSource {
    /// The address in use before switching to local mode, offered when switching back.
    private static let previousAddressKey = "relay.local.previousAddress"

    static var previousAddress: String? {
        UserDefaults.standard.string(forKey: previousAddressKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func useLocal() {
        let api = ApiManager.shared
        guard !api.isLocal else { return }
        if let address = api.apiUrl, !address.isEmpty {
            UserDefaults.standard.set(address, forKey: previousAddressKey)
        }
        switchTo(ApiManager.localURL)
    }

    static func useAddress(_ address: String) {
        switchTo(address)
    }

    private static func switchTo(_ address: String) {
        let model = AppServices.shared.boxModel
        Task {
            // Edits still waiting to be sent belong to the BoxJS they were made in.
            _ = await model.flushPendingDataUpdates()
            ApiManager.shared.apiUrl = address
            model.reset()
            model.fetchData()
        }
    }
}
