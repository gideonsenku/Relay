//
//  LocalBoxJS.swift
//  RelayMac
//
//  Local mode's BoxJS: chavy.boxjs.js itself (bundled, Resources/BoxJS), run in
//  Relay's script runtime the way Surge runs it for a request to boxjs.com. Relay's
//  BoxJS requests come here instead of going through a proxy tool, so the views,
//  view model and models are the same in both modes, and BoxJS's data rules
//  (subscriptions, sessions, backups, `@key.path`) are BoxJS's own.
//
//  Two endpoints are answered here rather than by the script:
//  - `/api/runScript`: the script runs in a context of its own (BoxJS would eval it
//    inside its own request), with its own time limit, and reports errors as Surge's
//    HTTP API does (`exception`).
//  - `/api/surge`: Surge's HTTP API; there is no Surge to forward to.
//
//  Backend requests run one at a time: BoxJS reads, changes and writes whole lists
//  (subscriptions, sessions), and two at once could lose one's change.
//
//  Foundation + JavaScriptCore only: Tools/ScriptRuntimeTests compiles it with swiftc.
//

import Foundation

final class LocalBoxJS: @unchecked Sendable {
    struct Response {
        var status: Int
        var headers: [String: String]
        var body: Data

        var text: String { String(decoding: body, as: UTF8.self) }
    }

    /// The address BoxJS sees requests for (it accepts boxjs.com / boxjs.net).
    static let origin = "http://boxjs.com"

    let store: ScriptStore
    let transport: ScriptHTTPTransport
    private let source: String
    private let gate = SerialGate()
    /// Backend problems and script runs, for Relay's log.
    var log: (@Sendable (String) -> Void)?
    /// What scripts post with `$notification.post` / `$.msg`.
    var notify: (@Sendable (ScriptNotification) -> Void)?
    /// For a script run without a timeout of its own.
    var defaultTimeLimit: TimeInterval = 120
    /// Subscriptions' `timeout`s were written for Surge's HTTP API (often 10–20 s);
    /// a local run gets at least this long.
    var minimumTimeLimit: TimeInterval = 30

    init(backendSource: String, store: ScriptStore, transport: ScriptHTTPTransport) {
        source = Self.shim + backendSource
        self.store = store
        self.transport = transport
    }

    /// BoxJS reports which proxy tool it runs in (`syscfgs.env`); here that's Relay.
    /// Function declarations are hoisted, so replacing one before BoxJS's code runs works.
    private static let shim = """
    ;(() => {
      const boxjsCfgs = getSystemCfgs
      getSystemCfgs = function () {
        const cfgs = boxjsCfgs()
        cfgs.env = 'Relay'
        cfgs.envs = [...(cfgs.envs || []), { id: 'Relay', icons: (cfgs.boxjs && cfgs.boxjs.icons) || [] }]
        return cfgs
      }
    })();

    """

    // MARK: Requests

    /// Answers one BoxJS request. `path` includes the query: "/api/save?appid=x".
    func respond(method: String, path: String, headers: [String: String] = [:], body: Data? = nil) async -> Response {
        let route = String(path.prefix { $0 != "?" })
        if method == "POST", route == "/api/runScript" {
            return await runScript(body)
        }
        if method == "POST", route == "/api/surge" {
            return Self.json(Data("{}".utf8))
        }
        await gate.enter()
        let response = await backend(method: method, path: path, headers: headers, body: body)
        await gate.leave()
        return response
    }

    private func backend(method: String, path: String, headers: [String: String], body: Data?) async -> Response {
        var requestHeaders = headers
        // BoxJS warns (by notification) about reads that don't come from its own page;
        // here every request is Relay's own.
        requestHeaders["Referer"] = Self.origin + "/"
        let request = ScriptIncomingRequest(url: Self.origin + path, method: method, headers: requestHeaders,
                                            body: body.map { String(decoding: $0, as: UTF8.self) })
        var options = ScriptRunOptions(name: "BoxJs", request: request)
        options.timeLimit = 120
        let result = await ScriptRun.run(source, options: options, store: store, transport: transport)
        for exception in result.exceptions {
            log?("BoxJS \(method) \(path): \(exception)")
        }
        guard result.outcome == .done,
              let done = result.doneValue.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
              let response = done["response"] as? [String: Any] else {
            let reason = result.outcome == .timedOut ? "处理超时" : (result.exceptions.first ?? "没有返回结果")
            return Response(status: 500, headers: [:], body: Data("本机 BoxJS 出错：\(reason)".utf8))
        }
        let status = (response["status"] as? NSNumber)?.intValue ?? 200
        let responseHeaders = (response["headers"] as? [String: Any])?.mapValues { "\($0)" } ?? [:]
        let responseBody: Data
        switch response["body"] {
        case let text as String: responseBody = Data(text.utf8)
        case nil, is NSNull: responseBody = Data()
        case let other: responseBody = (try? JSONSerialization.data(withJSONObject: other, options: [.fragmentsAllowed])) ?? Data()
        }
        return Response(status: status, headers: responseHeaders, body: responseBody)
    }

    // MARK: Running scripts

    /// `/api/runScript` with BoxJS's body: `{ url, isRemote: true }` or `{ script }`,
    /// plus optional `argument` and `timeout` (seconds).
    private func runScript(_ body: Data?) async -> Response {
        let options = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        var name = "脚本"
        var script = options["script"] as? String
        let isRemote = (options["isRemote"] as? Bool) == true || (options["isRemote"] as? String) == "true"
        if isRemote, let address = options["url"] as? String {
            name = URL(string: address).map { $0.deletingPathExtension().lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 } ?? name
            switch await fetchScript(address) {
            case .success(let text): script = text
            case .failure(let error):
                return Self.runResult(output: "", exception: "下载脚本失败：\(error)", done: nil)
            }
        }
        guard let script, !script.isEmpty else {
            return Self.runResult(output: "", exception: "没有要运行的脚本", done: nil)
        }

        var runOptions = ScriptRunOptions(name: name)
        if let argument = options["argument"] as? String, !argument.isEmpty { runOptions.argument = argument }
        let timeout = (options["timeout"] as? NSNumber)?.doubleValue ?? Double(options["timeout"] as? String ?? "")
        runOptions.timeLimit = max(timeout ?? defaultTimeLimit, minimumTimeLimit)

        log?("运行 \(name)")
        let result = await ScriptRun.run(script, options: runOptions, store: store, transport: transport, notify: notify)
        var output = result.logs
        // Errors after the start (in callbacks, rejected promises) don't stop a script;
        // list them in the output so the run's log shows them.
        let laterErrors = result.outcome == .threw ? Array(result.exceptions.dropFirst()) : result.exceptions
        output += laterErrors.map { "❗️ \($0)" }
        let exception: String?
        switch result.outcome {
        case .done, .endedWithoutDone: exception = nil
        case .threw: exception = result.exceptions.first ?? "脚本出错"
        case .timedOut: exception = "运行超过 \(Int(runOptions.timeLimit)) 秒，已停止"
        }
        log?("\(name)：\(exception ?? "完成")，\(String(format: "%.1f", result.duration)) 秒")
        return Self.runResult(output: output.joined(separator: "\n"), exception: exception, done: result.doneValue)
    }

    private func fetchScript(_ address: String) async -> Result<String, ScriptHTTPError> {
        guard let url = URL(string: address), url.scheme?.hasPrefix("http") == true else {
            return .failure(ScriptHTTPError(description: "地址无效"))
        }
        let request = ScriptHTTPRequest(method: "GET", url: url, headers: [:], body: nil, timeout: 30, followRedirects: true)
        return await withCheckedContinuation { continuation in
            transport.send(request) { outcome in
                switch outcome {
                case .success(let response) where (200..<300).contains(response.status):
                    continuation.resume(returning: .success(String(decoding: response.body, as: UTF8.self)))
                case .success(let response):
                    continuation.resume(returning: .failure(ScriptHTTPError(description: "HTTP \(response.status)")))
                case .failure(let error):
                    continuation.resume(returning: .failure(ScriptHTTPError(description: "\(error)")))
                }
            }
        }
    }

    /// BoxJS's `{ result, output }`, with `exception` as Surge's HTTP API reports it.
    private static func runResult(output: String, exception: String?, done: String?) -> Response {
        var object: [String: Any] = ["output": output]
        if let exception { object["exception"] = exception }
        if let done, let value = try? JSONSerialization.jsonObject(with: Data(done.utf8), options: [.fragmentsAllowed]) {
            object["result"] = value
        }
        return json((try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    private static func json(_ body: Data) -> Response {
        Response(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: body)
    }
}

/// One at a time, in arrival order.
actor SerialGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
