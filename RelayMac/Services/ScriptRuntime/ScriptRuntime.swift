//
//  ScriptRuntime.swift
//  RelayMac
//
//  Runs BoxJS-style scripts on this Mac, without a proxy tool (local mode).
//  Scripts see a Surge environment — `$environment['surge-version']` is what
//  Env.js and BoxJS look for, `$httpClient` + `$utils` what Peng-YM's OpenAPI
//  looks for — with `$httpClient`, `$persistentStore`, `$notification`, `$utils`,
//  `$done`, `$argument`, `$script`, `console`, timers and TextEncoder / TextDecoder.
//  Nothing here sees other apps' traffic, so rewrite scripts (the ones that
//  capture cookies) don't apply; `$request` exists only for a run given one
//  (BoxJS's own backend answering Relay, see LocalBoxJS).
//
//  Each run gets its own JSContext on its own serial queue; everything a script
//  calls back into (HTTP answers, timers) comes back to that queue. A run ends
//  when the script calls `$done`, when nothing is left that could call it, when
//  it throws at the top level, or at its time limit — JavaScriptCore's watchdog
//  then stops code that never yields, such as an endless loop.
//
//  Foundation + JavaScriptCore only: Tools/ScriptRuntimeTests compiles it with swiftc.
//

import Foundation
@preconcurrency import JavaScriptCore

// MARK: - What a script can reach

/// `$persistentStore`: text values by key, shared by every script, as in Surge.
protocol ScriptStore: AnyObject {
    func read(_ key: String) -> String?
    /// nil removes the key.
    @discardableResult
    func write(_ value: String?, forKey key: String) -> Bool
}

/// A thread-safe in-memory store (tests, and runs that shouldn't touch real data).
final class MemoryScriptStore: ScriptStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    var snapshot: [String: String] { lock.withLock { values } }

    func read(_ key: String) -> String? {
        lock.withLock { values[key] }
    }

    func write(_ value: String?, forKey key: String) -> Bool {
        lock.withLock { values[key] = value }
        return true
    }
}

struct ScriptHTTPRequest {
    var method: String
    var url: URL
    var headers: [String: String]
    var body: Data?
    /// Seconds, when the script set one.
    var timeout: TimeInterval?
    var followRedirects: Bool
}

struct ScriptHTTPResponse {
    var status: Int
    var headers: [String: String]
    var body: Data
}

struct ScriptHTTPError: Error, CustomStringConvertible {
    var description: String
}

/// `$httpClient`'s transport: URLSession for real runs, canned answers in tests.
/// `completion` may be called on any thread.
protocol ScriptHTTPTransport: Sendable {
    func send(_ request: ScriptHTTPRequest, completion: @escaping @Sendable (Result<ScriptHTTPResponse, Error>) -> Void)
}

struct ScriptNotification: Equatable {
    var title: String
    var subtitle: String
    var body: String
    /// Surge's `url` / `open-url`, Loon's `openUrl`.
    var openURL: String?
    var mediaURL: String?
}

/// The request an `http-request` script sees as `$request`.
struct ScriptIncomingRequest {
    var url: String
    var method: String
    var headers: [String: String]
    var body: String?
}

struct ScriptRunOptions {
    /// `$script.name`, and the key `$persistentStore.write(value)` uses without one.
    var name: String
    var argument: String?
    /// Makes this an `http-request` script with this `$request`.
    var request: ScriptIncomingRequest?
    /// Wall-clock limit for the whole run.
    var timeLimit: TimeInterval = 120
    /// Tests compress `setTimeout` / `setInterval` waits by this factor.
    var timerScale: Double = 1
    /// What `$environment['surge-version']` says.
    var surgeVersion = "5.20.0"
}

struct ScriptRunResult {
    enum Outcome: Equatable {
        /// Called `$done`.
        case done
        /// Nothing left to wait for and `$done` never called (Surge would wait out its timeout).
        case endedWithoutDone
        case timedOut
        /// Threw at the top level, before anything asynchronous could call `$done`.
        case threw
    }

    var outcome: Outcome
    /// What the script passed to `$done`, as JSON; nil without an argument.
    var doneValue: String?
    var logs: [String] = []
    /// Every uncaught exception, at the top level or in a callback.
    var exceptions: [String] = []
    /// Globals the script reached for that this environment doesn't define ("Can't find variable: x").
    var missingGlobals: Set<String> = []
    /// "GET https://…", in the order sent.
    var requests: [String] = []
    /// `$request` / `$response` were looked at: a rewrite script, or one that does both.
    var touchedRewriteGlobals: Set<String> = []
    var notifications: [ScriptNotification] = []
    var storeWrites = 0
    var duration: TimeInterval = 0
}

// MARK: - A run

final class ScriptRun: @unchecked Sendable {
    /// Runs `source` and returns when it ends (see `ScriptRunResult.Outcome`).
    static func run(_ source: String, options: ScriptRunOptions, store: ScriptStore,
                    transport: ScriptHTTPTransport,
                    notify: (@Sendable (ScriptNotification) -> Void)? = nil) async -> ScriptRunResult {
        let run = ScriptRun(options: options, store: store, transport: transport, notify: notify)
        return await withCheckedContinuation { continuation in
            run.start(source, continuation: continuation)
        }
    }

    private let options: ScriptRunOptions
    private let store: ScriptStore
    private let transport: ScriptHTTPTransport
    private let notify: (@Sendable (ScriptNotification) -> Void)?
    private let queue: DispatchQueue
    private let started = Date()

    // Touched only on `queue`.
    private var context: JSContext?
    private var timers: [Int: DispatchWorkItem] = [:]
    private var nextTimerID = 1
    private var pendingRequests = 0

    // Shared with the time-limit watchdog, which may fire while `queue` is busy in JS.
    private let lock = NSLock()
    private var result = ScriptRunResult(outcome: .done)
    private var finished = false
    private var continuation: CheckedContinuation<ScriptRunResult, Never>?

    private init(options: ScriptRunOptions, store: ScriptStore, transport: ScriptHTTPTransport,
                 notify: (@Sendable (ScriptNotification) -> Void)?) {
        self.options = options
        self.store = store
        self.transport = transport
        self.notify = notify
        queue = DispatchQueue(label: "relay.script-run", qos: .userInitiated)
    }

    private var isFinished: Bool { lock.withLock { finished } }

    private func start(_ source: String, continuation: CheckedContinuation<ScriptRunResult, Never>) {
        lock.withLock { self.continuation = continuation }
        // The watchdog lives off `queue`: a script stuck in a loop never gives `queue` back.
        DispatchQueue.global().asyncAfter(deadline: .now() + options.timeLimit) { [weak self] in
            self?.finish(.timedOut)
        }
        queue.async { [self] in
            let context = JSContext(virtualMachine: JSVirtualMachine())!
            self.context = context
            context.name = options.name
            var threwAtTopLevel = false
            context.exceptionHandler = { [unowned self] _, exception in
                threwAtTopLevel = true
                record(exception)
            }
            install(in: context)
            // Code that never returns to us (an endless loop) is stopped by the VM's
            // watchdog: it asks every second of CPU time, and we say stop once the run is over.
            if let setLimit = Self.setExecutionTimeLimit {
                setLimit(JSContextGetGroup(context.jsGlobalContextRef), 1, { _, info in
                    guard let info else { return false }
                    return Unmanaged<ScriptRun>.fromOpaque(info).takeUnretainedValue().isFinished
                }, Unmanaged.passUnretained(self).toOpaque())
            }
            // An async function that throws rejects its promise instead of raising an
            // exception; count those too (that's where most scripts' errors end up).
            let rejected: @convention(block) (JSValue, JSValue) -> Void = { [unowned self] _, reason in
                record(reason, prefix: "Unhandled rejection: ")
            }
            if let setCallback = Self.setUnhandledRejectionCallback,
               let handler = JSValue(object: Self.function(rejected), in: context),
               let object = JSValueToObject(context.jsGlobalContextRef, handler.jsValueRef, nil) {
                setCallback(context.jsGlobalContextRef, object, nil)
            }
            context.evaluateScript(source, withSourceURL: URL(string: "relay-script://\(options.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "script")"))
            if threwAtTopLevel, !isFinished {
                finish(.threw)
                return
            }
            // Exceptions from here on happen in callbacks; Surge keeps the script alive.
            context.exceptionHandler = { [unowned self] _, exception in record(exception) }
            checkIdle()
        }
    }

    // Two JavaScriptCore functions that aren't in the public headers (Relay for Mac ships
    // outside the App Store), looked up at run time. Without them, unhandled rejections go
    // unreported and an endless loop keeps its thread busy after the run has timed out.

    private typealias SetUnhandledRejectionCallback = @convention(c) (JSGlobalContextRef?, JSObjectRef?, UnsafeMutablePointer<JSValueRef?>?) -> Void
    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetExecutionTimeLimit = @convention(c) (JSContextGroupRef?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void

    private static func privateSymbol(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)  // RTLD_DEFAULT
    }

    private static let setUnhandledRejectionCallback: SetUnhandledRejectionCallback? =
        privateSymbol("JSGlobalContextSetUnhandledRejectionCallback").map { unsafeBitCast($0, to: SetUnhandledRejectionCallback.self) }

    private static let setExecutionTimeLimit: SetExecutionTimeLimit? =
        privateSymbol("JSContextGroupSetExecutionTimeLimit").map { unsafeBitCast($0, to: SetExecutionTimeLimit.self) }

    private func record(_ exception: JSValue?, prefix: String = "") {
        guard let exception else { return }
        var message = prefix + (exception.toString() ?? "exception")
        if let line = exception.objectForKeyedSubscript("line"), line.isNumber {
            message += " (line \(line.toInt32()))"
        }
        let missing = Self.missingGlobal(in: message)
        lock.withLock {
            result.exceptions.append(message)
            if let missing { result.missingGlobals.insert(missing) }
        }
    }

    /// "ReferenceError: Can't find variable: atob" → "atob".
    static func missingGlobal(in message: String) -> String? {
        guard let range = message.range(of: "Can't find variable: ") else { return nil }
        let name = message[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
        return name.isEmpty ? nil : String(name)
    }

    /// Ends the run once; later calls (a late `$done`, the watchdog) do nothing.
    private func finish(_ outcome: ScriptRunResult.Outcome) {
        let resumed: (CheckedContinuation<ScriptRunResult, Never>, ScriptRunResult)? = lock.withLock {
            guard !finished, let continuation else { return nil }
            finished = true
            result.outcome = outcome
            result.duration = Date().timeIntervalSince(started)
            self.continuation = nil
            return (continuation, result)
        }
        guard let (continuation, final) = resumed else { return }
        queue.async { [self] in
            timers.values.forEach { $0.cancel() }
            timers.removeAll()
            context?.exceptionHandler = nil
            context = nil
        }
        continuation.resume(returning: final)
    }

    /// Nothing pending (no timer, no request) means nothing can call `$done` any more.
    /// JavaScriptCore drains promise jobs before returning to us, so this is safe after any call into JS.
    private func checkIdle() {
        guard !isFinished, timers.isEmpty, pendingRequests == 0 else { return }
        finish(.endedWithoutDone)
    }

    // MARK: Globals

    /// A Swift block as a JavaScript function (JavaScriptCore needs the block object itself).
    private static func function<Block>(_ block: Block) -> AnyObject {
        unsafeBitCast(block, to: AnyObject.self)
    }

    private func install(in context: JSContext) {
        let global = context.globalObject!

        global.setValue(environment(in: context), forProperty: "$environment")
        let script = JSValue(newObjectIn: context)!
        script.setValue(options.name, forProperty: "name")
        script.setValue(options.request == nil ? "cron" : "http-request", forProperty: "type")
        script.setValue(JSValue(object: started, in: context), forProperty: "startTime")
        global.setValue(script, forProperty: "$script")
        if let argument = options.argument {
            global.setValue(argument, forProperty: "$argument")
        }

        let done: @convention(block) (JSValue) -> Void = { [unowned self] value in
            if !value.isUndefined,
               let json = value.context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value]),
               json.isString {
                lock.withLock { if !finished { result.doneValue = json.toString() } }
            }
            finish(.done)
        }
        global.setValue(Self.function(done), forProperty: "$done")

        global.setValue(console(in: context), forProperty: "console")
        global.setValue(persistentStore(in: context), forProperty: "$persistentStore")
        global.setValue(notification(in: context), forProperty: "$notification")
        global.setValue(httpClient(in: context), forProperty: "$httpClient")
        global.setValue(utils(in: context), forProperty: "$utils")
        installTimers(in: global)
        installHelpers(in: context)
    }

    /// `$request` / `$response` read as undefined but are noted; UTF-8 TextEncoder / TextDecoder.
    private func installHelpers(in context: JSContext) {
        let global = context.globalObject!
        let touch: @convention(block) (String) -> Void = { [unowned self] name in
            _ = lock.withLock { result.touchedRewriteGlobals.insert(name) }
        }
        let encode: @convention(block) (String) -> JSValue = { text in
            Self.uint8Array(Data(text.utf8), in: JSContext.current())
        }
        let decode: @convention(block) (JSValue) -> String = { bytes in
            String(decoding: Self.body(bytes) ?? Data(), as: UTF8.self)
        }
        global.setValue(Self.function(touch), forProperty: "__relayTouch")
        global.setValue(Self.function(encode), forProperty: "__relayUTF8Encode")
        global.setValue(Self.function(decode), forProperty: "__relayUTF8Decode")
        if let request = options.request {
            let object = JSValue(newObjectIn: context)!
            object.setValue(request.url, forProperty: "url")
            object.setValue(request.method, forProperty: "method")
            object.setValue(request.headers, forProperty: "headers")
            if let body = request.body { object.setValue(body, forProperty: "body") }
            global.setValue(object, forProperty: "$request")
        }
        context.evaluateScript("""
        (() => {
          for (const name of ['$request', '$response']) {
            if (Object.prototype.hasOwnProperty.call(globalThis, name)) continue;
            Object.defineProperty(globalThis, name, { get() { __relayTouch(name); return undefined; }, configurable: true });
          }
          globalThis.TextEncoder = class TextEncoder {
            get encoding() { return 'utf-8'; }
            encode(text = '') { return __relayUTF8Encode(String(text)); }
          };
          globalThis.TextDecoder = class TextDecoder {
            constructor(label = 'utf-8') { this.encoding = String(label).toLowerCase(); }
            decode(bytes) { return bytes === undefined ? '' : __relayUTF8Decode(bytes); }
          };
        })();
        """)
    }

    /// Surge's `$utils`: `ungzip` works; the GeoIP lookups have no database here and say so with "".
    private func utils(in context: JSContext) -> JSValue {
        let utils = JSValue(newObjectIn: context)!
        let lookup: @convention(block) (JSValue) -> String = { _ in "" }
        let ungzip: @convention(block) (JSValue) -> JSValue = { bytes in
            let data = Self.body(bytes).flatMap(Self.gunzip) ?? Data()
            return Self.uint8Array(data, in: JSContext.current())
        }
        utils.setValue(Self.function(lookup), forProperty: "geoip")
        utils.setValue(Self.function(lookup), forProperty: "ipasn")
        utils.setValue(Self.function(lookup), forProperty: "ipaso")
        utils.setValue(Self.function(ungzip), forProperty: "ungzip")
        return utils
    }

    /// gzip (RFC 1952) → bytes: skip the header, inflate the raw deflate stream.
    static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard index + 2 <= bytes.count else { return nil }
            index += 2 + Int(bytes[index]) + Int(bytes[index + 1]) << 8
        }
        if flags & 0x08 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }  // FNAME
        if flags & 0x10 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }  // FCOMMENT
        if flags & 0x02 != 0 { index += 2 }  // FHCRC
        guard index < bytes.count - 8 else { return nil }
        return try? (Data(bytes[index..<(bytes.count - 8)]) as NSData).decompressed(using: .zlib) as Data
    }

    private func environment(in context: JSContext) -> JSValue {
        let environment = JSValue(newObjectIn: context)!
        environment.setValue(options.surgeVersion, forProperty: "surge-version")
        environment.setValue("3000", forProperty: "surge-build")
        environment.setValue("macOS", forProperty: "system")
        environment.setValue(Locale.preferredLanguages.first ?? "zh-Hans", forProperty: "language")
        return environment
    }

    private func console(in context: JSContext) -> JSValue {
        let console = JSValue(newObjectIn: context)!
        for level in ["log", "info", "warn", "error", "debug"] {
            let write: @convention(block) () -> Void = { [unowned self] in
                let arguments = (JSContext.currentArguments() as? [JSValue]) ?? []
                let line = arguments.map { $0.toString() ?? "" }.joined(separator: " ")
                lock.withLock { result.logs.append(line) }
            }
            console.setValue(Self.function(write), forProperty: level)
        }
        return console
    }

    private func persistentStore(in context: JSContext) -> JSValue {
        let object = JSValue(newObjectIn: context)!
        let read: @convention(block) (JSValue) -> Any = { [unowned self] key in
            guard key.isString, let value = store.read(key.toString()) else { return NSNull() }
            return value
        }
        let write: @convention(block) () -> Bool = { [unowned self] in
            let arguments = (JSContext.currentArguments() as? [JSValue]) ?? []
            let value = arguments.first
            let key = arguments.count > 1 && arguments[1].isString ? arguments[1].toString()! : options.name
            // Surge keeps text; null / undefined clear the key.
            let text: String? = (value == nil || value!.isNull || value!.isUndefined) ? nil : value!.toString()
            lock.withLock { result.storeWrites += 1 }
            return store.write(text, forKey: key)
        }
        object.setValue(Self.function(read), forProperty: "read")
        object.setValue(Self.function(write), forProperty: "write")
        return object
    }

    private func notification(in context: JSContext) -> JSValue {
        let object = JSValue(newObjectIn: context)!
        let post: @convention(block) () -> Void = { [unowned self] in
            let arguments = (JSContext.currentArguments() as? [JSValue]) ?? []
            func text(_ index: Int) -> String {
                guard index < arguments.count, !arguments[index].isUndefined, !arguments[index].isNull else { return "" }
                return arguments[index].toString() ?? ""
            }
            var openURL: String?
            var mediaURL: String?
            if arguments.count > 3 {
                let extra = arguments[3]
                if extra.isString {
                    openURL = extra.toString()
                } else if extra.isObject {
                    for key in ["url", "open-url", "openUrl", "$open"] {
                        if let value = extra.objectForKeyedSubscript(key), value.isString { openURL = value.toString(); break }
                    }
                    for key in ["media-url", "mediaUrl", "$media"] {
                        if let value = extra.objectForKeyedSubscript(key), value.isString { mediaURL = value.toString(); break }
                    }
                }
            }
            let note = ScriptNotification(title: text(0), subtitle: text(1), body: text(2), openURL: openURL, mediaURL: mediaURL)
            lock.withLock { result.notifications.append(note) }
            notify?(note)
        }
        object.setValue(Self.function(post), forProperty: "post")
        return object
    }

    // MARK: Timers

    private func installTimers(in global: JSValue) {
        let setTimeout: @convention(block) () -> Int = { [unowned self] in schedule(repeating: false) }
        let setInterval: @convention(block) () -> Int = { [unowned self] in schedule(repeating: true) }
        let clear: @convention(block) (JSValue) -> Void = { [unowned self] id in
            guard id.isNumber else { return }
            timers.removeValue(forKey: Int(id.toInt32()))?.cancel()
        }
        global.setValue(Self.function(setTimeout), forProperty: "setTimeout")
        global.setValue(Self.function(setInterval), forProperty: "setInterval")
        global.setValue(Self.function(clear), forProperty: "clearTimeout")
        global.setValue(Self.function(clear), forProperty: "clearInterval")
    }

    /// `setTimeout(fn, ms, ...args)`: called from JS, so already on `queue`.
    private func schedule(repeating: Bool) -> Int {
        let arguments = (JSContext.currentArguments() as? [JSValue]) ?? []
        guard let callback = arguments.first, callback.isObject else { return 0 }
        let milliseconds = arguments.count > 1 && arguments[1].isNumber ? max(0, arguments[1].toDouble()) : 0
        let extra = Array(arguments.dropFirst(2))
        let id = nextTimerID
        nextTimerID += 1
        arm(id, callback: callback, extra: extra, after: milliseconds, repeating: repeating)
        return id
    }

    private func arm(_ id: Int, callback: JSValue, extra: [JSValue], after milliseconds: Double, repeating: Bool) {
        let item = DispatchWorkItem { [self] in
            guard !isFinished, timers[id] != nil else { return }
            if !repeating { timers.removeValue(forKey: id) }
            callback.call(withArguments: extra)
            if repeating, timers[id] != nil, !isFinished {
                arm(id, callback: callback, extra: extra, after: max(milliseconds, 1), repeating: true)
            }
            checkIdle()
        }
        timers[id] = item
        queue.asyncAfter(deadline: .now() + milliseconds * options.timerScale / 1000, execute: item)
    }

    // MARK: $httpClient

    private func httpClient(in context: JSContext) -> JSValue {
        let client = JSValue(newObjectIn: context)!
        for method in ["get", "post", "put", "delete", "head", "options", "patch"] {
            let send: @convention(block) () -> Void = { [unowned self] in
                let arguments = (JSContext.currentArguments() as? [JSValue]) ?? []
                guard let options = arguments.first else { return }
                let callback = arguments.count > 1 && arguments[1].isObject ? arguments[1] : nil
                request(method.uppercased(), options: options, callback: callback)
            }
            client.setValue(Self.function(send), forProperty: method)
        }
        return client
    }

    private func request(_ method: String, options value: JSValue, callback: JSValue?) {
        let parsed = Self.parseRequest(method, value)
        lock.withLock { result.requests.append("\(method) \(parsed.map(\.url.absoluteString) ?? value.toString() ?? "?")") }
        pendingRequests += 1
        guard let request = parsed else {
            queue.async { [self] in deliver(.failure(ScriptHTTPError(description: "Invalid URL")), binary: false, to: callback) }
            return
        }
        let binary = value.isObject && value.objectForKeyedSubscript("binary-mode")?.toBool() == true
        transport.send(request) { [self] outcome in
            self.queue.async { self.deliver(outcome, binary: binary, to: callback) }
        }
    }

    /// The callback gets `(error, response, body)`, as Surge calls it: `response`
    /// has `status` (and `statusCode`, which Loon-style scripts read) and `headers`.
    private func deliver(_ outcome: Result<ScriptHTTPResponse, Error>, binary: Bool, to callback: JSValue?) {
        pendingRequests -= 1
        guard !isFinished, let context else { return }
        if let callback {
            switch outcome {
            case .success(let response):
                let object = JSValue(newObjectIn: context)!
                object.setValue(response.status, forProperty: "status")
                object.setValue(response.status, forProperty: "statusCode")
                object.setValue(response.headers, forProperty: "headers")
                let body = binary ? Self.uint8Array(response.body, in: context) : JSValue(object: String(decoding: response.body, as: UTF8.self), in: context)!
                callback.call(withArguments: [NSNull(), object, body])
            case .failure(let error):
                callback.call(withArguments: ["\(error)", NSNull(), NSNull()])
            }
        }
        checkIdle()
    }

    static func parseRequest(_ method: String, _ value: JSValue) -> ScriptHTTPRequest? {
        if value.isString {
            guard let url = URL(string: value.toString()) else { return nil }
            return ScriptHTTPRequest(method: method, url: url, headers: [:], body: nil, timeout: nil, followRedirects: true)
        }
        guard value.isObject, let urlValue = value.objectForKeyedSubscript("url"), urlValue.isString,
              let url = URL(string: urlValue.toString()) else { return nil }
        // Each value through JavaScript's own String(): converting the whole object to a
        // dictionary first walks nested (or cyclic) values and can overflow the stack.
        var headers: [String: String] = [:]
        if let object = value.objectForKeyedSubscript("headers"), object.isObject,
           let keys = value.context.objectForKeyedSubscript("Object")?.invokeMethod("keys", withArguments: [object])?.toArray() {
            for case let key as String in keys {
                guard let header = object.objectForKeyedSubscript(key), !header.isUndefined, !header.isNull else { continue }
                headers[key] = header.toString()
            }
        }
        var timeout: TimeInterval?
        if let seconds = value.objectForKeyedSubscript("timeout"), seconds.isNumber {
            timeout = seconds.toDouble()
        }
        let redirect = value.objectForKeyedSubscript("auto-redirect")
        let follow = !(redirect?.isBoolean == true && redirect?.toBool() == false)
        return ScriptHTTPRequest(method: method, url: url, headers: headers,
                                 body: body(value.objectForKeyedSubscript("body")),
                                 timeout: timeout, followRedirects: follow)
    }

    /// A string as UTF-8, a typed array or ArrayBuffer as its bytes, any other object as JSON.
    static func body(_ value: JSValue?) -> Data? {
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        if value.isString { return Data(value.toString().utf8) }
        let context = value.context!
        let ref = context.jsGlobalContextRef
        var exception: JSValueRef?
        let type = JSValueGetTypedArrayType(ref, value.jsValueRef, &exception)
        if type != kJSTypedArrayTypeNone, let object = JSValueToObject(ref, value.jsValueRef, &exception) {
            if type == kJSTypedArrayTypeArrayBuffer {
                let length = JSObjectGetArrayBufferByteLength(ref, object, &exception)
                guard let bytes = JSObjectGetArrayBufferBytesPtr(ref, object, &exception) else { return Data() }
                return Data(bytes: bytes, count: length)
            }
            let length = JSObjectGetTypedArrayByteLength(ref, object, &exception)
            let offset = JSObjectGetTypedArrayByteOffset(ref, object, &exception)
            guard let bytes = JSObjectGetTypedArrayBytesPtr(ref, object, &exception) else { return Data() }
            return Data(bytes: bytes + offset, count: length)
        }
        if value.isObject, let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value]),
           json.isString {
            return Data(json.toString().utf8)
        }
        return Data((value.toString() ?? "").utf8)
    }

    static func uint8Array(_ data: Data, in context: JSContext) -> JSValue {
        let count = data.count
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: max(count, 1), alignment: 1)
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: count)
        var exception: JSValueRef?
        let array = JSObjectMakeTypedArrayWithBytesNoCopy(context.jsGlobalContextRef, kJSTypedArrayTypeUint8Array,
                                                          bytes, count, { bytes, _ in bytes?.deallocate() }, nil, &exception)
        return JSValue(jsValueRef: array, in: context)
    }
}
