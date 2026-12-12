//
//  LLMCore.swift
//  Relay
//
//  Provider-neutral request, result and streaming types for the assistant, plus the
//  HTTP/SSE plumbing shared by the three wire formats. Foundation-only.
//

import Foundation

// MARK: - Request

/// A resolved endpoint: everything needed to send one request.
struct LLMEndpoint: Equatable, Sendable {
    var style: AssistantAPIStyle
    var baseURL: String
    var apiKey: String
    var model: String
    /// `nil` lets the server decide (OpenAI styles); Anthropic requires a value.
    var maxOutputTokens: Int?
    /// Ask the model for a readable reasoning summary.
    var showThinking: Bool
    var anthropicVersion: String

    static let defaultAnthropicVersion = "2026-10-21"
    static let defaultAnthropicMaxTokens = 64000
}

struct LLMToolSpec: Sendable {
    let name: String
    let description: String
    /// JSON Schema of the arguments object.
    let parameters: JSONValue
}

struct LLMRequest: Sendable {
    let endpoint: LLMEndpoint
    let system: String
    let messages: [AssistantMessage]
    let tools: [LLMToolSpec]
    /// Overrides streaming, for the connection test.
    var stream: Bool = true
    /// Uses the Responses API's server-side background generation.
    var background: Bool = false
    /// The content of the messages' attachments, read from disk by the caller. An
    /// attachment without an entry is reported to the model as missing.
    var attachments: [UUID: LLMAttachmentContent] = [:]
}

/// What an attachment contributes to a request.
enum LLMAttachmentContent: Equatable, Sendable {
    case image(mediaType: String, base64: String)
    case text(String)
}

/// A user message as every protocol sends it: its images, and one text made of the
/// attachments (each wrapped in an `<attachment>` tag) followed by what the user typed.
struct LLMUserContent: Equatable {
    struct Image: Equatable {
        let mediaType: String
        let base64: String

        var dataURL: String { "data:\(mediaType);base64,\(base64)" }
    }

    var images: [Image] = []
    var text = ""

    var isEmpty: Bool { images.isEmpty && text.isEmpty }
}

enum LLMAttachments {
    /// Characters of one text attachment sent inline; the rest is read on demand with
    /// the `read_attachment` tool.
    static let inlineCharacterLimit = 30_000

    static func userContent(_ message: AssistantMessage, attachments: [UUID: LLMAttachmentContent]) -> LLMUserContent {
        var content = LLMUserContent()
        var parts: [String] = []
        for file in message.attachments {
            let entry = attachments[file.id]
            if case .image(let mediaType, let base64)? = entry {
                content.images.append(.init(mediaType: mediaType, base64: base64))
            }
            parts.append(describe(file, content: entry))
        }
        let typed = message.text
        if !typed.isEmpty { parts.append(typed) }
        content.text = parts.joined(separator: "\n\n")
        return content
    }

    /// The text standing for one attachment in the message.
    static func describe(_ file: AssistantFile, content: LLMAttachmentContent?) -> String {
        let name = file.name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ")
        switch content {
        case .image?:
            return "<attachment name=\"\(name)\" kind=\"image\"/>"
        case .text(let text)?:
            let tag = "<attachment name=\"\(name)\" kind=\"\(file.kind.rawValue)\" chars=\"\(text.count)\""
            guard text.count > inlineCharacterLimit else {
                return "\(tag)>\n\(text)\n</attachment>"
            }
            return "\(tag) truncated=\"true\">\n\(text.prefix(inlineCharacterLimit))\n</attachment>\n"
                + "（附件「\(name)」共 \(text.count) 字符，以上只是前 \(inlineCharacterLimit) 字符；需要其余部分时用 read_attachment 读取。）"
        case nil:
            return "<attachment name=\"\(name)\" kind=\"\(file.kind.rawValue)\" missing=\"true\"/>（这个附件的文件已不存在。）"
        }
    }
}

// MARK: - Result

enum LLMStopReason: Equatable, Sendable {
    case endTurn
    case toolUse
    case maxTokens
    case refusal(String?)
    case other(String)
}

struct LLMTurnResult: Sendable {
    var blocks: [AssistantBlock]
    var toolCalls: [AssistantToolCall]
    var replay: AssistantReplay?
    var stopReason: LLMStopReason
    var model: String?
}

enum LLMStreamEvent: Sendable {
    case textDelta(String)
    case thinkingDelta(String)
    case toolCallStarted(id: String, name: String)
    case toolCallArgumentsDelta(id: String, delta: String)
    case completed(LLMTurnResult)
}

enum LLMError: LocalizedError, Equatable {
    case notConfigured(String)
    case invalidURL(String)
    case http(status: Int, message: String)
    case stream(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured(let what): return "尚未配置\(what)"
        case .invalidURL(let url): return "API 地址无效：\(url)"
        case .http(let status, let message):
            let hint: String
            switch status {
            case 401, 403: hint = "（请检查 API Key）"
            case 404: hint = "（请检查 API 地址与协议是否匹配）"
            case 429: hint = "（请求过于频繁或额度不足）"
            default: hint = ""
            }
            return "HTTP \(status)\(hint)：\(message)"
        case .stream(let message): return message
        case .emptyResponse: return "模型没有返回内容"
        }
    }
}

// MARK: - Accumulators

/// Turns one provider's stream (or complete response) into neutral events and a result.
protocol LLMResponseAccumulator: AnyObject {
    /// Whether the provider already sent its terminal finish/stop marker for this turn.
    var hasFinishedTurn: Bool { get }
    /// One SSE `data:` payload, with the `event:` name that preceded it if any.
    func consume(event: String?, data: String) throws -> [LLMStreamEvent]
    /// A non-streaming response body (servers that ignore `stream: true`).
    func consumeComplete(_ json: JSONValue) throws -> [LLMStreamEvent]
    func finish() throws -> LLMTurnResult
}

/// Builds the ordered block list as deltas arrive.
struct LLMBlockBuilder {
    private(set) var blocks: [AssistantBlock] = []

    mutating func append(_ kind: AssistantBlock.Kind, _ text: String) {
        guard !text.isEmpty else { return }
        if kind != .toolCall, let last = blocks.indices.last, blocks[last].kind == kind {
            blocks[last].text += text
        } else {
            blocks.append(AssistantBlock(id: "b\(blocks.count)", kind: kind, text: text))
        }
    }

    mutating func toolCall(_ id: String) {
        blocks.append(AssistantBlock(id: "b\(blocks.count)", kind: .toolCall, text: id))
    }
}

// MARK: - URLs

enum LLMURL {
    enum Target {
        case generate
        case models
    }

    private static let fullEndpointSuffixes = ["/chat/completions", "/responses", "/messages"]

    /// Resolves the URL a request goes to.
    ///
    /// The base may be a bare host (`https://api.deepseek.com`), a versioned root
    /// (`https://api.openai.com/v1`, `https://ark.cn-beijing.volces.com/api/v3`) or,
    /// as an escape hatch, the full endpoint itself.
    static func resolve(base rawBase: String, style: AssistantAPIStyle, target: Target) throws -> URL {
        var base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = style.profileKind.defaultBaseURL }
        if !base.contains("://") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }

        guard var components = URLComponents(string: base), let host = components.host, !host.isEmpty,
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw LLMError.invalidURL(rawBase)
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }

        if let suffix = fullEndpointSuffixes.first(where: { path.lowercased().hasSuffix($0) }) {
            if target == .generate {
                return try url(components, path: path, raw: rawBase)
            }
            path = String(path.dropLast(suffix.count))
            components.path = path
            return try url(components, path: path + "/models", raw: rawBase)
        }

        let leaf: String
        switch (style, target) {
        case (.openAIChat, .generate): leaf = "/chat/completions"
        case (.openAIResponses, .generate): leaf = "/responses"
        case (.anthropic, .generate): leaf = "/messages"
        case (_, .models): leaf = "/models"
        }

        switch style.profileKind {
        case .openAI:
            // OpenAI-style roots carry their version; a bare host means `/v1`.
            if path.isEmpty { path = "/v1" }
        case .anthropic:
            // Anthropic's SDK base URL is the bare host; `/v1` is part of the path.
            if !path.hasSuffix("/v1") { path += "/v1" }
        }
        return try url(components, path: path + leaf, raw: rawBase)
    }

    private static func url(_ components: URLComponents, path: String, raw: String) throws -> URL {
        var copy = components
        copy.path = path
        guard let url = copy.url else { throw LLMError.invalidURL(raw) }
        return url
    }

    /// Whether requests go to Anthropic's own API, where its beta features exist.
    static func isOfficialAnthropic(_ url: URL) -> Bool {
        url.host?.lowercased() == "api.anthropic.com"
    }
}

// MARK: - Error bodies

enum LLMErrorText {
    /// The message in an error body: OpenAI `{error: {message}}`, Anthropic
    /// `{type: "error", error: {type, message}}`, or other common shapes.
    static func message(from data: Data) -> String {
        if let json = try? JSONValue.parse(data), let message = message(in: json) {
            return message
        }
        let text = String(decoding: data.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<") { return "服务返回了网页而不是 API 响应，请检查 API 地址" }
        return text.isEmpty ? "（空响应）" : text
    }

    static func message(in json: JSONValue) -> String? {
        if let error = json["error"] {
            if let text = error.stringValue, !text.isEmpty { return text }
            if let text = error["message"]?.stringValue, !text.isEmpty {
                if let type = (error["type"] ?? error["code"])?.scalarText, !type.isEmpty, type != text {
                    return "\(text)（\(type)）"
                }
                return text
            }
        }
        if let text = json["message"]?.stringValue, !text.isEmpty { return text }
        if let text = json["detail"]?.stringValue, !text.isEmpty { return text }
        return nil
    }
}

// MARK: - Transport

/// A single reader owns the SSE request. Interrupting just its URL task allows
/// the existing Responses recovery path to fetch the result without a second POST.
final class LLMStreamControl: @unchecked Sendable {
    private let lock = NSLock()
    private var reader: URLSessionDataTask?
    private var lastEvent = ProcessInfo.processInfo.systemUptime
    private var expired = false
    private let idleTimeout: TimeInterval

    init(idleTimeout: TimeInterval = 120) {
        self.idleTimeout = idleTimeout
    }

    func recoverByID() {
        let task = lock.withLock { reader }
        task?.cancel()
    }

    fileprivate func receivedEvent() {
        lock.withLock { lastEvent = ProcessInfo.processInfo.systemUptime }
    }

    fileprivate var timedOut: Bool { lock.withLock { expired } }

    fileprivate func watch(_ task: URLSessionDataTask) -> Task<Void, Never> {
        lock.withLock {
            reader = task
            lastEvent = ProcessInfo.processInfo.systemUptime
        }
        return Task {
            while !Task.isCancelled {
                let remaining = lock.withLock { () -> TimeInterval in
                    let time = idleTimeout - (ProcessInfo.processInfo.systemUptime - lastEvent)
                    if time <= 0, reader != nil { expired = true }
                    return time
                }
                guard remaining > 0 else { task.cancel(); return }
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                catch { return }
            }
        }
    }

    fileprivate func detach() {
        lock.withLock { reader = nil }
    }
}

enum LLMTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        // Idle time between bytes: reasoning models can think quietly for a while.
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 3600
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    static func jsonRequest(url: URL, headers: [String: String], body: JSONValue, stream: Bool) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        request.httpBody = try encoder.encode(body)
        return request
    }

    /// Sends `request` and feeds the SSE (or plain JSON) response to `accumulator`.
    static func stream(_ request: URLRequest,
                       accumulator: LLMResponseAccumulator,
                       session: URLSession = LLMTransport.session,
                       backgroundEndpoint: LLMEndpoint? = nil,
                       control: LLMStreamControl = LLMStreamControl(),
                       onBackgroundResponse: (@Sendable (String) async -> Void)? = nil) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let responses = backgroundEndpoint == nil ? nil : accumulator as? OpenAIResponsesAccumulator
                var reportedResponseID = false

                func reportResponseID() async {
                    guard !reportedResponseID, let id = responses?.responseID else { return }
                    reportedResponseID = true
                    await onBackgroundResponse?(id)
                }

                do {
                    let result: LLMTurnResult
                    do {
                        try await readResponse(
                            request, accumulator: accumulator, session: session,
                            continuation: continuation, control: control,
                            didConsume: responses == nil ? nil : reportResponseID
                        )
                        try Task.checkCancellation()
                        if backgroundEndpoint != nil && !accumulator.hasFinishedTurn {
                            throw LLMError.stream("后台响应的连接已中断")
                        }
                        result = try accumulator.finish()
                    } catch {
                        try Task.checkCancellation()
                        guard let endpoint = backgroundEndpoint, let id = responses?.responseID else { throw error }
                        await reportResponseID()
                        result = try await OpenAIResponsesBackground.retrieve(id, endpoint: endpoint, session: session)
                    }
                    try Task.checkCancellation()
                    continuation.yield(.completed(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func readResponse(
        _ request: URLRequest, accumulator: LLMResponseAccumulator, session: URLSession,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation,
        control: LLMStreamControl,
        didConsume: (() async -> Void)?
    ) async throws {
        let responseStream = try await LLMResponseStream.open(session, request)
        defer { responseStream.task.cancel() }
        let http = responseStream.response
        guard (200..<300).contains(http.statusCode) else {
            let body = try await collect(responseStream, limit: 64 * 1024)
            throw LLMError.http(status: http.statusCode, message: LLMErrorText.message(from: body))
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("application/json") {
            let body = try await collect(responseStream, limit: 16 * 1024 * 1024)
            let json = try JSONValue.parse(body)
            if let message = LLMErrorText.message(in: json), json["error"] != nil {
                throw LLMError.stream(message)
            }
            let events = try accumulator.consumeComplete(json)
            await didConsume?()
            for event in events { continuation.yield(event) }
            return
        }

        let watchdog = control.watch(responseStream.task)
        defer {
            watchdog.cancel()
            control.detach()
        }
        var reader = SSELineReader()
        var eventName: String?
        var done = false

        func handle(line: String) async throws {
            if line.hasPrefix("event:") {
                eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                return
            }
            guard line.hasPrefix("data:") else { return }
            var payload = String(line.dropFirst(5))
            if payload.hasPrefix(" ") { payload.removeFirst() }
            if payload == "[DONE]" {
                done = true
                return
            }
            let events = try accumulator.consume(event: eventName, data: payload)
            if !events.isEmpty || accumulator.hasFinishedTurn { control.receivedEvent() }
            await didConsume?()
            for event in events { continuation.yield(event) }
            eventName = nil
        }

        do {
            for try await chunk in responseStream.chunks {
                try Task.checkCancellation()
                for line in reader.push(chunk) {
                    try await handle(line: line)
                    if accumulator.hasFinishedTurn { return }
                    if done { break }
                }
                if done { break }
            }
            try Task.checkCancellation()
            if !done, let trailing = reader.finish() {
                try await handle(line: trailing)
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            if control.timedOut { throw LLMError.stream("模型长时间没有返回新内容，请检查连接后重试。") }
            if let urlError = error as? URLError, urlError.code == .cancelled { throw error }
            // A provider may close the connection immediately after its terminal marker.
            guard accumulator.hasFinishedTurn else { throw error }
            if let trailing = reader.finish() {
                try? await handle(line: trailing)
            }
        }
    }

    static func collect(_ responseStream: LLMResponseStream, limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in responseStream.chunks {
            try Task.checkCancellation()
            let remaining = limit - data.count
            guard remaining > 0 else {
                responseStream.task.cancel()
                break
            }
            if chunk.count >= remaining {
                data.append(chunk.prefix(remaining))
                responseStream.task.cancel()
                break
            } else {
                data.append(chunk)
            }
        }
        try Task.checkCancellation()
        return data
    }

    static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
        return data
    }

    /// `GET …/models`, which OpenAI and Anthropic both answer with `{data: [{id}]}`.
    static func listModels(_ endpoint: LLMEndpoint) async throws -> [String] {
        let url = try LLMURL.resolve(base: endpoint.baseURL, style: endpoint.style, target: .models)
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (name, value) in authHeaders(endpoint) { request.setValue(value, forHTTPHeaderField: name) }
        if endpoint.style == .anthropic {
            // A page of 1000 covers every catalog in practice.
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "limit", value: "1000")]
            request.url = components?.url ?? url
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LLMError.stream("服务响应异常") }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.http(status: http.statusCode, message: LLMErrorText.message(from: data))
        }
        let json = try JSONValue.parse(data)
        let entries = json["data"]?.arrayValue ?? json["models"]?.arrayValue ?? json.arrayValue ?? []
        let ids = entries.compactMap { ($0["id"] ?? $0["name"])?.stringValue ?? $0.stringValue }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.sorted()
    }

    static func authHeaders(_ endpoint: LLMEndpoint) -> [String: String] {
        switch endpoint.style {
        case .openAIChat, .openAIResponses:
            return ["Authorization": "Bearer \(endpoint.apiKey)"]
        case .anthropic:
            return ["x-api-key": endpoint.apiKey, "anthropic-version": endpoint.anthropicVersion]
        }
    }
}

// MARK: - Entry point

enum LLMClient {
    static func makeAccumulator(for style: AssistantAPIStyle) -> LLMResponseAccumulator {
        switch style {
        case .openAIChat: return OpenAIChatAccumulator()
        case .openAIResponses: return OpenAIResponsesAccumulator()
        case .anthropic: return AnthropicAccumulator()
        }
    }

    static func urlRequest(for request: LLMRequest) throws -> URLRequest {
        let endpoint = request.endpoint
        guard !endpoint.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.notConfigured(" API Key")
        }
        guard !endpoint.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.notConfigured("模型")
        }
        let url = try LLMURL.resolve(base: endpoint.baseURL, style: endpoint.style, target: .generate)
        if request.background {
            guard endpoint.style == .openAIResponses, url.path.lowercased().hasSuffix("/responses") else {
                throw LLMError.stream("后台生成需要 Responses API")
            }
        }
        var headers = LLMTransport.authHeaders(endpoint)
        let body: JSONValue
        switch endpoint.style {
        case .openAIChat:
            body = OpenAIChatFormat.body(for: request)
        case .openAIResponses:
            body = OpenAIResponsesFormat.body(for: request)
        case .anthropic:
            let official = LLMURL.isOfficialAnthropic(url)
            body = AnthropicFormat.body(for: request, official: official)
            if let beta = AnthropicFormat.betaHeader(for: request, official: official) {
                headers["anthropic-beta"] = beta
            }
        }
        return try LLMTransport.jsonRequest(url: url, headers: headers, body: body, stream: request.stream)
    }

    /// Streams one model turn. The last event is `.completed`. For background
    /// generation, waits for the ID checkpoint before sending further events.
    static func stream(
        _ request: LLMRequest, session: URLSession = LLMTransport.session,
        control: LLMStreamControl = LLMStreamControl(),
        onBackgroundResponse: (@Sendable (String) async -> Void)? = nil
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        do {
            let urlRequest = try urlRequest(for: request)
            return LLMTransport.stream(
                urlRequest, accumulator: makeAccumulator(for: request.endpoint.style), session: session,
                backgroundEndpoint: request.background ? request.endpoint : nil,
                control: control,
                onBackgroundResponse: onBackgroundResponse
            )
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    static func resumeBackgroundResponse(
        _ id: String, endpoint: LLMEndpoint, session: URLSession = LLMTransport.session
    ) async throws -> LLMTurnResult {
        try await OpenAIResponsesBackground.retrieve(id, endpoint: endpoint, session: session)
    }

    static func cancelBackgroundResponse(
        _ id: String, endpoint: LLMEndpoint, session: URLSession = LLMTransport.session
    ) async throws {
        try await OpenAIResponsesBackground.cancel(id, endpoint: endpoint, session: session)
    }
}

/// Per-task `URLSessionDataDelegate` stream so data chunks already received before a
/// disconnect are delivered in order before any terminal error surfaces (unlike `URLSession.bytes`).
struct LLMResponseStream: Sendable {
    let response: HTTPURLResponse
    let chunks: AsyncThrowingStream<Data, Error>
    let task: URLSessionDataTask

    static func open(_ session: URLSession, _ request: URLRequest) async throws -> LLMResponseStream {
        if Task.isCancelled { throw URLError(.cancelled) }
        let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .unbounded)
        let delegate = Delegate(continuation)
        let task = session.dataTask(with: request)
        task.delegate = delegate
        continuation.onTermination = { @Sendable _ in task.cancel() }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<HTTPURLResponse, Error>) in
                delegate.awaitResponse(c)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return LLMResponseStream(response: response, chunks: chunks, task: task)
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let continuation: AsyncThrowingStream<Data, Error>.Continuation
        private var waiting: CheckedContinuation<HTTPURLResponse, Error>?
        private var ended: Error?

        init(_ continuation: AsyncThrowingStream<Data, Error>.Continuation) {
            self.continuation = continuation
        }

        func awaitResponse(_ c: CheckedContinuation<HTTPURLResponse, Error>) {
            lock.lock()
            let early = ended
            if early == nil { waiting = c }
            lock.unlock()
            if let early { c.resume(throwing: early) }
        }

        private func takeWaiting() -> CheckedContinuation<HTTPURLResponse, Error>? {
            lock.lock()
            defer {
                waiting = nil
                lock.unlock()
            }
            return waiting
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                takeWaiting()?.resume(throwing: URLError(.badServerResponse))
                return
            }
            completionHandler(.allow)
            takeWaiting()?.resume(returning: http)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            continuation.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let failure = error ?? URLError(.badServerResponse)
            lock.lock()
            ended = failure
            let c = waiting
            waiting = nil
            lock.unlock()
            c?.resume(throwing: failure)
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }
}

/// Splits arbitrary `Data` chunks into UTF-8 lines delimited by `\n`, stripping trailing `\r`.
struct SSELineReader {
    private var buffer = Data()

    mutating func push(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var lines: [String] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            lines.append(Self.decodeLine(buffer[start..<newline]))
            start = buffer.index(after: newline)
        }
        if start > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<start)
        }
        return lines
    }

    mutating func finish() -> String? {
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll(keepingCapacity: false) }
        return Self.decodeLine(buffer[...])
    }

    private static func decodeLine(_ slice: Data.SubSequence) -> String {
        var end = slice.endIndex
        while end > slice.startIndex, slice[slice.index(before: end)] == 0x0D {
            end = slice.index(before: end)
        }
        return String(decoding: slice[slice.startIndex..<end], as: UTF8.self)
    }
}

// MARK: - Helpers

extension JSONValue {
    /// Parses tool-call argument text into an object; `nil` when it is not one.
    static func toolArguments(_ text: String) -> [String: JSONValue]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        return (try? JSONValue.parse(trimmed))?.objectValue
    }
}
