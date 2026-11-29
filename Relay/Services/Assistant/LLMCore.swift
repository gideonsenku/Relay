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
    static func stream(_ request: URLRequest, accumulator: LLMResponseAccumulator) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw LLMError.stream("服务响应异常")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        let body = try await collect(bytes, limit: 64 * 1024)
                        throw LLMError.http(status: http.statusCode, message: LLMErrorText.message(from: body))
                    }

                    let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                    if contentType.contains("application/json") {
                        // A server that ignored `stream: true`.
                        let body = try await collect(bytes, limit: 16 * 1024 * 1024)
                        let json = try JSONValue.parse(body)
                        if let message = LLMErrorText.message(in: json), json["error"] != nil {
                            throw LLMError.stream(message)
                        }
                        for event in try accumulator.consumeComplete(json) { continuation.yield(event) }
                    } else {
                        var eventName: String?
                        for try await rawLine in bytes.lines {
                            try Task.checkCancellation()
                            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                            if line.hasPrefix("event:") {
                                eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                                continue
                            }
                            guard line.hasPrefix("data:") else { continue }
                            var payload = String(line.dropFirst(5))
                            if payload.hasPrefix(" ") { payload.removeFirst() }
                            if payload == "[DONE]" { break }
                            for event in try accumulator.consume(event: eventName, data: payload) {
                                continuation.yield(event)
                            }
                            eventName = nil
                        }
                    }
                    try Task.checkCancellation()
                    continuation.yield(.completed(try accumulator.finish()))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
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

    /// Streams one model turn. The last event is `.completed`.
    static func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        do {
            let urlRequest = try urlRequest(for: request)
            return LLMTransport.stream(urlRequest, accumulator: makeAccumulator(for: request.endpoint.style))
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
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
