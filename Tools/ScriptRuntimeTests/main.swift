//
//  main.swift
//  Local mode: unit checks of the Surge-style script runtime
//  (RelayMac/Services/ScriptRuntime), of local BoxJS (RelayMac/Services/LocalBoxJS:
//  the bundled chavy.boxjs.js answering Relay's requests), and a compatibility run
//  over real BoxJS subscriptions' scripts against a mock network.
//
//    Tools/ScriptRuntimeTests/run.sh                    # unit checks
//    RELAY_ENV_JS=../scripts/Env.js Tools/ScriptRuntimeTests/run.sh
//                                                       # also Env.js itself (not in this repo: GPL)
//    Tools/ScriptRuntimeTests/run.sh --compat <corpus>  # corpus from fetch-corpus.py
//
//  Nothing here reaches the network: every `$httpClient` call is answered by a mock.
//

import Foundation

// MARK: - Minimal test runner

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("  ✗ \(message)  (line \(line))")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: UInt = #line) {
    check(actual == expected, "\(message): expected \(expected), got \(actual)", line: line)
}

func suite(_ name: String, _ body: () async throws -> Void) async {
    print("• \(name)")
    do { try await body() } catch { failures += 1; print("  ✗ threw \(error)") }
}

// MARK: - Mock network

/// Answers every request from `handler`, a moment later on another thread, and keeps what it was sent.
final class MockTransport: ScriptHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [ScriptHTTPRequest] = []
    private let handler: @Sendable (ScriptHTTPRequest) -> Result<ScriptHTTPResponse, Error>

    init(_ handler: @escaping @Sendable (ScriptHTTPRequest) -> Result<ScriptHTTPResponse, Error>) {
        self.handler = handler
    }

    var requests: [ScriptHTTPRequest] { lock.withLock { sent } }

    func send(_ request: ScriptHTTPRequest, completion: @escaping @Sendable (Result<ScriptHTTPResponse, Error>) -> Void) {
        lock.withLock { sent.append(request) }
        let answer = handler(request)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.002) { completion(answer) }
    }

    /// 200 with an empty JSON object, for anything.
    static func emptyJSON() -> MockTransport {
        MockTransport { _ in .success(ScriptHTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))) }
    }
}

func run(_ source: String, name: String = "test", argument: String? = nil, timeLimit: TimeInterval = 5,
         store: ScriptStore = MemoryScriptStore(), transport: ScriptHTTPTransport = MockTransport.emptyJSON(),
         timerScale: Double = 1) async -> ScriptRunResult {
    var options = ScriptRunOptions(name: name, argument: argument)
    options.timeLimit = timeLimit
    options.timerScale = timerScale
    return await ScriptRun.run(source, options: options, store: store, transport: transport)
}

// MARK: - Unit checks

func unitChecks() async {
    await suite("environment looks like Surge") {
        let result = await run("""
        const env = typeof $environment !== 'undefined' && $environment['surge-version'] ? 'Surge'
          : typeof module !== 'undefined' ? 'Node' : typeof $task !== 'undefined' ? 'QX' : 'other';
        console.log(env, typeof require, typeof $loon, typeof $rocket, typeof $request, $script.name, $script.type);
        $done();
        """, name: "签到")
        expectEqual(result.outcome, .done, "outcome")
        expectEqual(result.logs, ["Surge undefined undefined undefined undefined 签到 cron"], "globals")
    }

    await suite("$persistentStore keeps text, null clears") {
        let store = MemoryScriptStore(["seed": "1"])
        let result = await run("""
        $persistentStore.write('v1', 'k1');
        console.log($persistentStore.read('k1'), $persistentStore.read('nope'), $persistentStore.read('seed'));
        $persistentStore.write(42, 'n');
        $persistentStore.write(null, 'k1');
        console.log(String($persistentStore.read('k1')));
        $persistentStore.write('own');
        $done();
        """, name: "mine", store: store)
        expectEqual(result.logs, ["v1 null 1", "null"], "reads")
        expectEqual(store.snapshot["n"], "42", "numbers become text")
        expectEqual(store.snapshot["k1"], nil, "null removes")
        expectEqual(store.snapshot["mine"], "own", "no key: the script's name")
        expectEqual(result.storeWrites, 4, "writes counted")
    }

    await suite("$httpClient: request, callback shape, errors") {
        let transport = MockTransport { request in
            if request.url.host == "down.test" { return .failure(ScriptHTTPError(description: "timed out")) }
            return .success(ScriptHTTPResponse(status: 201, headers: ["X-A": "1"], body: Data("hello".utf8)))
        }
        let result = await run("""
        $httpClient.post({ url: 'https://example.test/a?b=1', headers: { 'Content-Type': 'application/json' }, body: { a: 1 }, 'auto-redirect': false, timeout: 7 },
          (e, r, b) => {
            console.log(e, r.status, r.statusCode, r.headers['X-A'], b);
            $httpClient.get('https://down.test/x', (e2, r2, b2) => { console.log(e2, r2, b2); $done(); });
          });
        """, transport: transport)
        expectEqual(result.outcome, .done, "outcome")
        expectEqual(result.logs, ["null 201 201 1 hello", "timed out null null"], "callbacks")
        expectEqual(result.requests, ["POST https://example.test/a?b=1", "GET https://down.test/x"], "requests")
        let first = transport.requests.first
        expectEqual(first.flatMap { String(data: $0.body ?? Data(), encoding: .utf8) }, #"{"a":1}"#, "object body as JSON")
        expectEqual(first?.headers["Content-Type"], "application/json", "headers")
        expectEqual(first?.followRedirects, false, "auto-redirect: false")
        expectEqual(first?.timeout, 7, "timeout")
    }

    await suite("binary-mode answers with a Uint8Array; typed-array bodies are sent as bytes") {
        let transport = MockTransport { _ in .success(ScriptHTTPResponse(status: 200, headers: [:], body: Data([1, 2, 3]))) }
        let result = await run("""
        $httpClient.post({ url: 'https://example.test/bin', 'binary-mode': true, body: new Uint8Array([9, 8]) }, (e, r, b) => {
          console.log(b instanceof Uint8Array, b.length, b[2]);
          $done();
        });
        """, transport: transport)
        expectEqual(result.logs, ["true 3 3"], "binary body")
        expectEqual(transport.requests.first?.body, Data([9, 8]), "typed array sent as bytes")
    }

    await suite("timers: order, clearTimeout, setInterval") {
        let result = await run("""
        setTimeout(() => console.log('b'), 20);
        setTimeout(() => console.log('a'), 10);
        const t = setTimeout(() => console.log('never'), 5);
        clearTimeout(t);
        let n = 0;
        const i = setInterval(() => { n++; if (n === 3) { clearInterval(i); console.log('ticks', n); } }, 5);
        setTimeout((x) => { console.log(x); $done(); }, 60, 'end');
        """)
        expectEqual(result.logs, ["a", "ticks 3", "b", "end"], "order")
    }

    await suite("async / await with Env-style wait") {
        let result = await run("""
        const wait = (ms) => new Promise((r) => setTimeout(r, ms));
        (async () => { await wait(10); console.log('after'); })().finally(() => $done());
        """)
        expectEqual(result.outcome, .done, "outcome")
        expectEqual(result.logs, ["after"], "logs")
    }

    await suite("how runs end") {
        let idle = await run("console.log('no done')")
        expectEqual(idle.outcome, .endedWithoutDone, "nothing pending, no $done")

        let threw = await run("undefinedFunction()")
        expectEqual(threw.outcome, .threw, "top-level throw")
        expectEqual(threw.missingGlobals, ["undefinedFunction"], "missing global")

        let rejected = await run("(async () => { atob('eA==') })(); setTimeout(() => $done(), 10);")
        expectEqual(rejected.outcome, .done, "async throw doesn't end it")
        expectEqual(rejected.missingGlobals, ["atob"], "missing global inside async code")
        check(rejected.exceptions.first?.hasPrefix("Unhandled rejection") == true, "rejection recorded")

        let callbackThrow = await run("setTimeout(() => { throw new Error('boom') }, 1); setTimeout(() => $done(), 20);")
        expectEqual(callbackThrow.outcome, .done, "a throw in a callback doesn't end it")
        check(callbackThrow.exceptions.first?.contains("boom") == true, "callback exception recorded")

        let forever = await run("setInterval(() => {}, 10)", timeLimit: 0.3)
        expectEqual(forever.outcome, .timedOut, "time limit")

        let twice = await run("$done({ a: 1 }); console.log('still runs'); $done({ b: 2 });")
        expectEqual(twice.outcome, .done, "second $done ignored")
        expectEqual(twice.doneValue, #"{"a":1}"#, "$done's value")

        // The watchdog stops code that never returns, so the thread is free again.
        let started = Date()
        let loop = await run("console.log('start'); while (true) {}", timeLimit: 0.5)
        expectEqual(loop.outcome, .timedOut, "endless loop times out")
        let stopped = await run("let n = 0; setTimeout(() => { while (true) { n++ } }, 1);", timeLimit: 0.5)
        expectEqual(stopped.outcome, .timedOut, "endless loop in a callback times out")
        check(Date().timeIntervalSince(started) < 5, "both within their limits")
    }

    await suite("$utils, TextEncoder / TextDecoder, $request noticed") {
        // gzip of "hi"
        let gzipped: [UInt8] = [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0xcb, 0xc8, 0x04, 0x00, 0xac, 0x2a, 0x93, 0xd8, 0x02, 0x00, 0x00, 0x00]
        let result = await run("""
        const openapi = typeof $httpClient !== 'undefined' && typeof $utils !== 'undefined';
        const bytes = new TextEncoder().encode('é中');
        const text = new TextDecoder().decode($utils.ungzip(new Uint8Array([\(gzipped.map(String.init).joined(separator: ","))])));
        console.log(openapi, bytes.length, new TextDecoder('utf-8').decode(bytes), text, $utils.geoip('1.1.1.1') === '', typeof $request);
        $done();
        """)
        expectEqual(result.logs, ["true 5 é中 hi true undefined"], "helpers")
        expectEqual(result.touchedRewriteGlobals, ["$request"], "typeof $request noted")
    }

    await suite("$argument, $notification") {
        let result = await run("""
        $notification.post('标题', '副标题', '正文', { 'open-url': 'https://a.test', 'media-url': 'https://m.test/p.png' });
        $notification.post('only title');
        console.log($argument);
        $done();
        """, argument: "a=1&b=2")
        expectEqual(result.logs, ["a=1&b=2"], "argument")
        expectEqual(result.notifications, [
            ScriptNotification(title: "标题", subtitle: "副标题", body: "正文", openURL: "https://a.test", mediaURL: "https://m.test/p.png"),
            ScriptNotification(title: "only title", subtitle: "", body: "", openURL: nil, mediaURL: nil),
        ], "notifications")
    }

    // Env.js (chavyleung/scripts, GPL) isn't in this repo; pass its path to check the real thing.
    if let path = ProcessInfo.processInfo.environment["RELAY_ENV_JS"],
       let env = try? String(contentsOfFile: path, encoding: .utf8) {
        await suite("Env.js takes the Surge path") {
            // `@obj.a.b` reads the key `obj` and walks into its JSON.
            let store = MemoryScriptStore(["obj": #"{"a":{"b":"1"}}"#])
            let transport = MockTransport { _ in .success(ScriptHTTPResponse(status: 200, headers: [:], body: Data(#"{"ok":true}"#.utf8))) }
            let result = await run(env + """

            const $ = new Env('EnvCheck');
            !(async () => {
              $.log($.getEnv(), $.isSurge());
              $.setdata('v', 'plain');
              $.log($.getdata('plain'), $.getdata('@obj.a.b'));
              await new Promise((ok) => $.get({ url: 'https://example.test/' }, (e, r, b) => { $.log(e, r.status, b); ok(); }));
              await $.wait(10);
              $.msg('title', 'sub', 'body');
            })().catch((e) => $.logErr(e)).finally(() => $.done());
            """, store: store, transport: transport)
            expectEqual(result.outcome, .done, "outcome")
            // $.log joins its arguments with line breaks.
            check(result.logs.contains("Surge\ntrue"), "Env sees Surge: \(result.logs)")
            check(result.logs.contains("v\n1"), "getdata incl. @key.path: \(result.logs)")
            check(result.logs.contains("null\n200\n{\"ok\":true}"), "$.get: \(result.logs)")
            expectEqual(result.notifications.first?.title, "title", "$.msg posts")
            expectEqual(result.exceptions, [], "no exceptions")
        }
    }
}

// MARK: - Cron (scheduled tasks)

func cronChecks() async {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    func at(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)!
    }
    func next(_ expression: String, after text: String) -> String {
        guard let schedule = CronSchedule(expression) else { return "invalid" }
        guard let date = schedule.next(after: at(text), calendar: calendar) else { return "never" }
        let formatter = DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss EEE"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    await suite("cron: next run") {
        // 2026-12-01 is a Tuesday.
        expectEqual(next("0 8 * * *", after: "2026-12-01 07:59:30"), "2026-12-01 08:00:00 Tue", "later today")
        expectEqual(next("0 8 * * *", after: "2026-12-01 08:00:00"), "2026-12-02 08:00:00 Wed", "strictly after")
        expectEqual(next("*/15 * * * *", after: "2026-12-01 10:07:00"), "2026-12-01 10:15:00 Tue", "every 15 minutes")
        expectEqual(next("0 9 * * 1-5", after: "2026-12-04 10:00:00"), "2026-12-07 09:00:00 Mon", "weekdays skip the weekend")
        expectEqual(next("0 8 * * MON", after: "2026-12-01 00:00:00"), "2026-12-07 08:00:00 Mon", "weekday names")
        expectEqual(next("0 8 * * 7", after: "2026-12-01 00:00:00"), "2026-12-06 08:00:00 Sun", "7 is Sunday")
        expectEqual(next("30 0 1 * *", after: "2026-12-01 00:30:00"), "2027-01-01 00:30:00 Fri", "monthly, across the year")
        expectEqual(next("0 0 1 * 1", after: "2026-12-01 00:00:01"), "2026-12-07 00:00:00 Mon", "day or weekday")
        expectEqual(next("0 30 8 * * *", after: "2026-12-01 08:00:00"), "2026-12-01 08:30:00 Tue", "six fields, seconds first")
        expectEqual(next("15 * * * * *", after: "2026-12-01 08:00:20"), "2026-12-01 08:01:15 Tue", "seconds")
        expectEqual(next("0 0 30 2 *", after: "2026-12-01 00:00:00"), "never", "no February 30th")
        expectEqual(next("5/20 8 * * *", after: "2026-12-01 08:06:00"), "2026-12-01 08:25:00 Tue", "start/step")
        for bad in ["61 * * * *", "a b c", "* * * *", "0 25 * * *", "*/0 * * * *", "5-1 * * * *"] {
            check(CronSchedule(bad) == nil, "invalid: \(bad)")
        }
    }

    await suite("cron: last missed run, words") {
        let schedule = CronSchedule("0 8 * * *")!
        let last = schedule.last(after: at("2026-12-01 00:00:00"), upTo: at("2026-12-03 12:00:00"), calendar: calendar)
        expectEqual(last, at("2026-12-03 08:00:00"), "latest occurrence in a window")
        expectEqual(schedule.last(after: at("2026-12-03 08:00:00"), upTo: at("2026-12-03 12:00:00"), calendar: calendar), nil, "none after the last")
        let words = ["0 8 * * *": "每天 08:00", "0 */2 * * *": "每 2 小时", "30 9 * * 1-5": "工作日 09:30",
                     "0 8,20 * * *": "每天 08:00、20:00", "*/30 * * * *": "每 30 分钟", "0 8 * * 1": "每周一 08:00",
                     "0 10 * * 0,6": "周末 10:00", "5 * * * *": "每小时第 5 分", "0 0 8 * * *": "每天 08:00",
                     "0 9 1 * *": "每月 1 日 09:00", "0 8 * 1 *": "0 8 * 1 *"]
        for (expression, expected) in words {
            expectEqual(CronSchedule(expression)?.summary, expected, expression)
        }
    }
}

// MARK: - Local BoxJS

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func object(_ response: LocalBoxJS.Response) -> [String: Any] {
    ((try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]) ?? [:]
}

func localBoxJSChecks() async {
    guard let source = try? String(contentsOf: repoRoot.appendingPathComponent("RelayMac/Resources/BoxJS/chavy.boxjs.js"), encoding: .utf8) else {
        failures += 1
        print("✗ RelayMac/Resources/BoxJS/chavy.boxjs.js not found")
        return
    }
    let subURL = "https://subs.test/demo.boxjs.json"
    let subscription = """
    {"id":"demo.sub","name":"演示订阅","apps":[{"id":"demo.app","name":"演示应用","keys":["demo_token"],
     "settings":[{"id":"demo_token","name":"Token","val":"","type":"text"}],"script":"https://subs.test/demo.js"}]}
    """
    let demoScript = """
    const token = $persistentStore.read('demo_token');
    console.log('token', token);
    $httpClient.get('https://api.test/sign', (e, r, b) => {
      $persistentStore.write(b + ':' + token, 'demo_result');
      $notification.post('演示', '', b);
      $done({ ok: true });
    });
    """
    let transport = MockTransport { request in
        let url = request.url.absoluteString
        func ok(_ text: String) -> Result<ScriptHTTPResponse, Error> { .success(ScriptHTTPResponse(status: 200, headers: [:], body: Data(text.utf8))) }
        if url.hasPrefix(subURL) { return ok(subscription) }
        if url == "https://subs.test/demo.js" { return ok(demoScript) }
        if url == "https://api.test/sign" { return ok("signed") }
        return .success(ScriptHTTPResponse(status: 404, headers: [:], body: Data()))
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("relay-local-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store: SQLiteScriptStore
    do {
        store = try SQLiteScriptStore(fileURL: directory.appendingPathComponent("store.sqlite"))
    } catch {
        failures += 1
        print("✗ store: \(error)")
        return
    }
    let box = LocalBoxJS(backendSource: source, store: store, transport: transport)
    box.minimumTimeLimit = 0
    let notes = NoteBox()
    box.notify = { notes.append($0) }
    func post(_ path: String, _ body: Any) async -> LocalBoxJS.Response {
        let data = try! JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
        return await box.respond(method: "POST", path: path, headers: ["Content-Type": "application/json"], body: data)
    }

    await suite("local BoxJS: boxdata from an empty store") {
        let started = Date()
        let response = await box.respond(method: "GET", path: "/query/boxdata")
        let elapsed = Date().timeIntervalSince(started)
        expectEqual(response.status, 200, "status")
        let data = object(response)
        expectEqual((data["syscfgs"] as? [String: Any])?["env"] as? String, "Relay", "env")
        check(data["usercfgs"] is [String: Any], "usercfgs")
        check((data["sysapps"] as? [Any])?.isEmpty == false, "built-in apps")
        print("  boxdata: \(Int(elapsed * 1000)) ms")
    }

    await suite("local BoxJS: subscription, settings, sessions") {
        var data = object(await post("/api/addAppSub", ["url": subURL, "enable": true, "id": "demo.sub"]))
        let caches = data["appSubCaches"] as? [String: Any]
        expectEqual(((caches?[subURL] as? [String: Any])?["apps"] as? [Any])?.count, 1, "subscription cached")

        data = object(await post("/api/save", [["key": "demo_token", "val": "abc"]]))
        expectEqual((data["datas"] as? [String: Any])?["demo_token"] as? String, "abc", "saved value in datas")
        expectEqual(store.read("demo_token"), "abc", "stored as text")

        _ = await post("/api/save", [["key": "@demo_obj.name", "val": "x"]])
        expectEqual(store.read("demo_obj"), #"{"name":"x"}"#, "@key.path writes into JSON")

        let session = ["id": "s1", "name": "账号一", "appId": "demo.app", "appName": "演示应用", "enable": true, "createTime": "2026-12-01",
                       "datas": [["key": "demo_token", "val": "abc"]]] as [String: Any]
        _ = await post("/api/save", [["key": "chavy_boxjs_sessions", "val": "[\(String(decoding: try JSONSerialization.data(withJSONObject: session), as: UTF8.self))]"]])
        data = object(await post("/api/save?appid=demo.app", [["key": "chavy_boxjs_cur_sessions", "val": #"{"demo.app":"s1"}"#]]))
        expectEqual((data["sessions"] as? [Any])?.count, 1, "session listed")
        expectEqual((data["curSessions"] as? [String: Any])?["demo.app"] as? String, "s1", "current session")

        let query = object(await box.respond(method: "GET", path: "/query/data/demo_token"))
        expectEqual(query["val"] as? String, "abc", "/query/data")
    }

    await suite("local BoxJS: runScript from a URL, in its own context") {
        let response = object(await post("/api/runScript", ["url": "https://subs.test/demo.js", "isRemote": true]))
        expectEqual(response["exception"] as? String, nil, "no exception")
        expectEqual(response["output"] as? String, "token abc", "output")
        expectEqual((response["result"] as? [String: Any])?["ok"] as? Bool, true, "result is $done's value")
        expectEqual(store.read("demo_result"), "signed:abc", "script wrote to the shared store")
        expectEqual(notes.all.map(\.body), ["signed"], "notification")

        let text = object(await post("/api/runScript", ["script": "console.log($argument); undefinedThing()", "argument": "a=1"]))
        expectEqual(text["output"] as? String, "a=1", "argument")
        check((text["exception"] as? String)?.contains("undefinedThing") == true, "top-level error as exception")

        let missing = object(await post("/api/runScript", ["url": "https://subs.test/gone.js", "isRemote": true]))
        expectEqual(missing["exception"] as? String, "下载脚本失败：HTTP 404", "missing script")

        let slow = object(await post("/api/runScript", ["script": "while (true) {}", "timeout": 0.2]))
        check((slow["exception"] as? String)?.contains("已停止") == true, "time limit")
    }

    await suite("local BoxJS: backups") {
        var data = object(await post("/api/saveGlobalBak", ["id": "bak1", "name": "测试备份", "tags": [], "createTime": "2026-12-01"]))
        expectEqual((data["globalbaks"] as? [Any])?.count, 1, "backup listed")
        _ = await post("/api/save", [["key": "demo_token", "val": "changed"]])
        data = object(await post("/api/revertGlobalBak", ["id": "bak1"]))
        expectEqual(store.read("demo_token"), "abc", "restored")

        let backup = object(await box.respond(method: "GET", path: "/query/baks/bak1"))
        check(backup["chavy_boxjs_userCfgs"] != nil, "backup content")
        var imported = ["id": "bak2", "name": "导入", "createTime": "2026-12-01"] as [String: Any]
        var content = backup
        content["demo_token"] = "from-import"
        imported["bak"] = content
        _ = await post("/api/impGlobalBak", imported)
        data = object(await post("/api/revertGlobalBak", ["id": "bak2"]))
        expectEqual(store.read("demo_token"), "from-import", "imported backup applied")
        expectEqual((data["globalbaks"] as? [Any])?.count, 2, "both backups listed")
    }

    await localImportChecks(source: source)

    await suite("local BoxJS: requests take turns") {
        let started = Date()
        async let a = box.respond(method: "GET", path: "/query/boxdata")
        async let b = post("/api/save", [["key": "turns", "val": "1"]])
        async let c = box.respond(method: "GET", path: "/query/boxdata")
        let statuses = await [a.status, b.status, c.status]
        expectEqual(statuses, [200, 200, 200], "all answered")
        print("  three requests: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        expectEqual(store.summary().keys > 5, true, "store summary")
    }
}

/// Import: one BoxJS (the "phone") is served over the mock network; another one, empty, takes its data.
func localImportChecks(source: String) async {
    let subURL = "https://subs.test/demo.boxjs.json"
    let subscription = #"{"id":"demo.sub","name":"演示订阅","apps":[{"id":"demo.app","name":"演示应用","keys":["demo_token","@demo_obj.name"]}]}"#
    let subTransport = MockTransport { request in
        request.url.absoluteString.hasPrefix(subURL)
            ? .success(ScriptHTTPResponse(status: 200, headers: [:], body: Data(subscription.utf8)))
            : .success(ScriptHTTPResponse(status: 404, headers: [:], body: Data()))
    }
    let phone = LocalBoxJS(backendSource: source, store: MemoryScriptStore(), transport: subTransport)
    func post(_ box: LocalBoxJS, _ path: String, _ body: Any) async -> LocalBoxJS.Response {
        await box.respond(method: "POST", path: path, headers: ["Content-Type": "application/json"],
                          body: try! JSONSerialization.data(withJSONObject: body))
    }
    _ = await post(phone, "/api/addAppSub", ["url": subURL, "enable": true, "id": "demo.sub"])
    _ = await post(phone, "/api/save", [["key": "demo_token", "val": "phone-token"], ["key": "@demo_obj.name", "val": "n"]])
    _ = await post(phone, "/api/saveGlobalBak", ["id": "phone-bak", "name": "手机上的备份", "createTime": "2026-11-30"])
    _ = await post(phone, "/api/save", [["key": "chavy_boxjs_sessions", "val": #"[{"id":"s1","name":"账号","appId":"demo.app","datas":[]}]"#]])
    let boxdata = await phone.respond(method: "GET", path: "/query/boxdata").body
    let backup = await phone.respond(method: "GET", path: "/query/baks/phone-bak").body

    let network = MockTransport { request in
        switch request.url.absoluteString {
        case "http://phone.test:9999/query/boxdata": return .success(ScriptHTTPResponse(status: 200, headers: [:], body: boxdata))
        case "http://phone.test:9999/query/baks/phone-bak": return .success(ScriptHTTPResponse(status: 200, headers: [:], body: backup))
        default: return .success(ScriptHTTPResponse(status: 404, headers: [:], body: Data("<html>".utf8)))
        }
    }
    let store = MemoryScriptStore(["demo_token": "mac-token"])
    let mac = LocalBoxJS(backendSource: source, store: store, transport: network)

    await suite("import a BoxJS's data") {
        let summary = try await LocalImport.run(from: " phone.test:9999/#/ ", into: mac, transport: network)
        expectEqual(summary.subscriptions, 1, "subscriptions")
        expectEqual(summary.apps, 1, "apps")
        expectEqual(summary.sessions, 1, "sessions")
        expectEqual(summary.backups, 1, "the phone's backup copied")
        expectEqual(store.read("demo_token"), "phone-token", "value imported")
        expectEqual(store.read("demo_obj"), #"{"name":"n"}"#, "@key.path value imported")
        let data = object(await mac.respond(method: "GET", path: "/query/boxdata"))
        expectEqual(((data["usercfgs"] as? [String: Any])?["appsubs"] as? [Any])?.count, 1, "subscription listed")
        check(((data["appSubCaches"] as? [String: Any])?[subURL] as? [String: Any]) != nil, "subscription cache imported, no refetch needed")
        let names = (data["globalbaks"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        expectEqual(names, ["手机上的备份", "从 phone.test 导入"], "backups")

        expectEqual(summary.previousBackupID, nil, "nothing to keep from before")

        _ = await mac.respond(method: "POST", path: "/api/save", headers: ["Content-Type": "application/json"],
                              body: Data(#"[{"key":"demo_token","val":"edited-on-mac"}]"#.utf8))
        let again = try await LocalImport.run(from: "http://phone.test:9999", into: mac, transport: network)
        expectEqual(again.backups, 0, "a backup already here isn't copied twice")
        check(again.previousBackupID != nil, "local data with subscriptions is kept first")
        let kept = object(await mac.respond(method: "GET", path: "/query/baks/\(again.previousBackupID ?? "")"))
        expectEqual(kept["demo_token"] as? String, "edited-on-mac", "the kept backup has the local value")

        do {
            _ = try await LocalImport.run(from: "http://phone.test:9999/box", into: mac, transport: network)
            check(false, "a wrong address fails")
        } catch {
            expectEqual("\(error)", "BoxJS 返回 HTTP 404", "wrong address explained")
        }
    }
}

final class NoteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var notes: [ScriptNotification] = []
    func append(_ note: ScriptNotification) { lock.withLock { notes.append(note) } }
    var all: [ScriptNotification] { lock.withLock { notes } }
}

// MARK: - Compatibility run

struct CorpusEntry: Decodable {
    let subscription: String
    let app: String
    let appName: String
    let keys: [String]
    let url: String
    let file: String
}

struct CompatRow {
    let entry: CorpusEntry
    let pass: String
    let result: ScriptRunResult

    /// Where the run ended up, for the summary.
    var category: String {
        let missing = result.missingGlobals
        // Looked for the traffic it rewrites and sent nothing itself.
        if !result.touchedRewriteGlobals.isEmpty, result.requests.isEmpty, result.outcome != .timedOut { return "rewrite" }
        if !missing.isDisjoint(with: ["require", "module", "process", "__dirname"]) { return "node-only" }
        if !missing.isDisjoint(with: ["$task", "$prefs", "$notify"]) { return "quanx-only" }
        switch result.outcome {
        case .done: return result.requests.isEmpty ? "done-no-network" : "done-network"
        case .endedWithoutDone: return result.exceptions.isEmpty ? "no-done" : "no-done-error"
        case .timedOut: return "timeout"
        case .threw: return "threw"
        }
    }
}

func compat(corpus: URL) async throws {
    let manifest = try JSONDecoder().decode([CorpusEntry].self, from: Data(contentsOf: corpus.appendingPathComponent("manifest.json")))
    print("corpus: \(manifest.count) scripts")
    // Libraries scripts download and eval at run time (fetch-corpus.py --deps), served for real;
    // everything else gets the empty-JSON answer.
    let deps = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: corpus.appendingPathComponent("deps.json")))) ?? [:]
    let depBodies = deps.compactMapValues { try? Data(contentsOf: corpus.appendingPathComponent($0)) }
    print("served libraries: \(depBodies.count)")
    let transport = MockTransport { request in
        if let body = depBodies[request.url.absoluteString] {
            return .success(ScriptHTTPResponse(status: 200, headers: ["Content-Type": "application/javascript"], body: body))
        }
        return .success(ScriptHTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)))
    }
    // Two passes: an empty store (a fresh install), then each app's own keys filled
    // with a placeholder, so scripts that stop at "no cookie" get further.
    let passes: [(String, (CorpusEntry) -> [String: String])] = [
        ("empty", { _ in [:] }),
        ("keys", { entry in Dictionary(entry.keys.map { ($0, "relay-compat-placeholder") }, uniquingKeysWith: { a, _ in a }) }),
    ]
    var rows: [CompatRow] = []
    for (pass, seed) in passes {
        let started = Date()
        rows += await withTaskGroup(of: CompatRow?.self) { group in
            var results: [CompatRow] = []
            var index = 0
            func add() {
                guard index < manifest.count else { return }
                let entry = manifest[index]
                index += 1
                group.addTask {
                    guard let source = try? String(contentsOf: corpus.appendingPathComponent(entry.file), encoding: .utf8) else { return nil }
                    var options = ScriptRunOptions(name: entry.appName)
                    options.timeLimit = 20
                    options.timerScale = 0.01
                    let result = await ScriptRun.run(source, options: options, store: MemoryScriptStore(seed(entry)),
                                                     transport: transport)
                    return CompatRow(entry: entry, pass: pass, result: result)
                }
            }
            for _ in 0..<12 { add() }
            while let row = await group.next() {
                if let row { results.append(row) }
                add()
            }
            return results
        }
        print("pass \(pass): \(String(format: "%.0f", Date().timeIntervalSince(started))) s")
    }

    // Report: one row per script and pass.
    var tsv = ["pass\tcategory\tsubscription\tapp\turl\trequests\twrites\tnotifications\tmissing\tfirst exception\tduration\trequested"]
    for row in rows.sorted(by: { ($0.pass, $0.entry.url) < ($1.pass, $1.entry.url) }) {
        let r = row.result
        let exception = (r.exceptions.first ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        tsv.append([row.pass, row.category, row.entry.subscription, row.entry.appName, row.entry.url,
                    "\(r.requests.count)", "\(r.storeWrites)", "\(r.notifications.count)",
                    r.missingGlobals.sorted().joined(separator: ","), String(exception.prefix(200)),
                    String(format: "%.2f", r.duration),
                    r.requests.prefix(5).joined(separator: " ")].joined(separator: "\t"))
    }
    try tsv.joined(separator: "\n").write(to: corpus.appendingPathComponent("report.tsv"), atomically: true, encoding: .utf8)

    for pass in passes.map(\.0) {
        let mine = rows.filter { $0.pass == pass }
        print("\n== pass \(pass): \(mine.count) scripts")
        let categories = Dictionary(grouping: mine, by: \.category).mapValues(\.count).sorted { $0.value > $1.value }
        for (category, count) in categories {
            print(String(format: "  %-16@ %4d  %5.1f%%", category as NSString, count, Double(count) * 100 / Double(max(mine.count, 1))))
        }
        var missing: [String: Int] = [:]
        for row in mine { for name in row.result.missingGlobals { missing[name, default: 0] += 1 } }
        print("  missing globals: " + missing.sorted { $0.value > $1.value }.prefix(15).map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        var errors: [String: Int] = [:]
        for row in mine where row.category == "threw" || row.category == "no-done-error" {
            let message = row.result.exceptions.first ?? ""
            let kind = message.components(separatedBy: ":").prefix(2).joined(separator: ":").prefix(70)
            errors[String(kind), default: 0] += 1
        }
        print("  top errors:")
        for (message, count) in errors.sorted(by: { $0.value > $1.value }).prefix(10) { print("    \(count)  \(message)") }
    }
    print("\nreport: \(corpus.appendingPathComponent("report.tsv").path)")
}

// MARK: - Main

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--compat"), index + 1 < arguments.count {
    try await compat(corpus: URL(fileURLWithPath: arguments[index + 1]))
} else {
    await unitChecks()
    await cronChecks()
    await localBoxJSChecks()
    print(failures == 0 ? "\n✓ \(checks) checks passed" : "\n✗ \(failures) of \(checks) checks failed")
    exit(failures == 0 ? 0 : 1)
}
