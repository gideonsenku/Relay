//
//  AssistantModels.swift
//  Relay
//
//  The assistant's transcript, kept independent of any provider's wire format so a
//  conversation survives switching between the OpenAI and Anthropic protocols.
//  Foundation-only (see `Tools/ModelTests`).
//

import Foundation

// MARK: - Protocol choice

/// The request/response structure the assistant speaks.
enum AssistantAPIStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// `POST /v1/chat/completions` — the de-facto standard most vendors implement.
    case openAIChat
    /// `POST /v1/responses` — OpenAI's Responses API.
    case openAIResponses
    /// `POST /v1/messages` — Anthropic's Messages API.
    case anthropic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAIChat: return "OpenAI Chat Completions"
        case .openAIResponses: return "OpenAI Responses"
        case .anthropic: return "Anthropic Messages"
        }
    }

    var shortTitle: String {
        switch self {
        case .openAIChat: return "OpenAI"
        case .openAIResponses: return "Responses"
        case .anthropic: return "Anthropic"
        }
    }

    var subtitle: String {
        switch self {
        case .openAIChat: return "兼容 OpenAI、DeepSeek、Kimi、通义千问等绝大多数服务"
        case .openAIResponses: return "OpenAI 新版 Responses API（/v1/responses）"
        case .anthropic: return "Claude 官方接口及 Anthropic 协议兼容服务"
        }
    }

    /// The two OpenAI styles share one endpoint profile: the same key and base URL
    /// serve both.
    var profileKind: AssistantProfileKind {
        switch self {
        case .openAIChat, .openAIResponses: return .openAI
        case .anthropic: return .anthropic
        }
    }
}

/// Which saved endpoint (base URL, key, model) a style uses.
enum AssistantProfileKind: String, Codable, CaseIterable, Sendable {
    case openAI
    case anthropic

    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: return ""
        case .anthropic: return "claude-opus-5-5"
        }
    }
}

// MARK: - Transcript

/// One call the model asked for, and what came of it.
struct AssistantToolCall: Identifiable, Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        /// Still streaming its arguments.
        case pending
        case awaitingApproval
        case running
        case succeeded
        case failed
        case denied
        case cancelled
        case outcomeUnknown

        var isFinished: Bool {
            switch self {
            case .succeeded, .failed, .denied, .cancelled, .outcomeUnknown: return true
            case .pending, .awaitingApproval, .running: return false
            }
        }
    }

    /// The provider's call id (`toolu_…`, `call_…`); results are matched by it.
    let id: String
    let name: String
    /// The arguments as the model wrote them: JSON text, possibly invalid.
    var arguments: String
    var status: Status
    /// What is sent back to the model as the result.
    var output: String?
    /// The file the call produced (`export_file`), shown as a card the user can open.
    var file: AssistantFile?

    init(id: String, name: String, arguments: String, status: Status = .pending, output: String? = nil,
         file: AssistantFile? = nil) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.status = status
        self.output = output
        self.file = file
    }

    var isError: Bool {
        switch status {
        case .failed, .denied, .cancelled, .outcomeUnknown: return true
        default: return false
        }
    }

    /// Opt in individually. Some tools without an approval card still write to BoxJS.
    var allowsBackgroundExecution: Bool {
        switch name {
        case "get_environment", "search_apps", "get_app", "list_subscriptions",
             "read_data", "list_backups", "read_attachment": return true
        default: return false
        }
    }

    private static let unknownOutcomeOutput = "无法确认操作是否已生效。请先核实实际状态，再决定是否重试。"

    /// Ends an interrupted call without treating a started operation as cancelled.
    mutating func markInterrupted(cancelledOutput: String) {
        switch status {
        case .running:
            status = .outcomeUnknown
            output = Self.unknownOutcomeOutput
        case .pending, .awaitingApproval:
            status = .cancelled
            if output == nil || output?.isEmpty == true { output = cancelledOutput }
        case .succeeded, .failed, .denied, .cancelled, .outcomeUnknown:
            break
        }
    }

    /// The result text every provider requires for every call it was given.
    var outputForModel: String {
        if let output, !output.isEmpty { return output }
        switch status {
        case .denied: return "用户拒绝执行此操作。"
        case .cancelled, .pending, .awaitingApproval: return "操作未执行：用户已停止。"
        case .outcomeUnknown, .running: return Self.unknownOutcomeOutput
        case .failed: return "操作失败。"
        case .succeeded: return "（无输出）"
        }
    }
}

/// A piece of an assistant reply, in the order it was produced.
struct AssistantBlock: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case text
        case thinking
        /// `text` holds the `AssistantToolCall.id`.
        case toolCall
    }

    var id: String
    var kind: Kind
    var text: String
}

/// Provider-native content of a reply, replayed verbatim when the conversation stays
/// on the protocol that produced it (thinking signatures, reasoning items).
struct AssistantReplay: Codable, Equatable, Sendable {
    let style: AssistantAPIStyle
    let payload: JSONValue
}

/// A provider-owned response that may outlive the app. No API key is written to the transcript.
struct AssistantPendingResponse: Codable, Equatable, Sendable {
    let id: String
    let turnID: UUID
    let endpointFingerprint: String
    let boxURLFingerprint: String
    var pushOriginFingerprint: String?
}

/// A complete model reply paused between tools. Never restore a grant or replay a dispatched write.
struct AssistantPendingTools: Codable, Equatable, Sendable {
    let turnID: UUID
    let endpointFingerprint: String
    let boxURLFingerprint: String
    let usesRemoteResponses: Bool
    var pushOriginFingerprint: String?
}

struct AssistantMessage: Identifiable, Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    var createdAt: Date
    var blocks: [AssistantBlock]
    var toolCalls: [AssistantToolCall]
    /// Files the user sent with the message.
    var attachments: [AssistantFile]
    var replay: AssistantReplay?
    /// Why the reply ended early (output limit, refusal, stopped by the user).
    var note: String?
    var error: String?
    var model: String?
    /// Set on an in-flight disk snapshot so cold launch can recover it.
    var isInProgress: Bool?
    var pendingResponse: AssistantPendingResponse?
    /// Kept separately so a failed cancellation can never resume the tool loop.
    var pendingCancellation: AssistantPendingResponse?
    var pendingTools: AssistantPendingTools?
    var boxURLFingerprint: String?

    var hasContinuation: Bool { pendingResponse != nil || pendingTools != nil }
    var hasSuccessfulTools: Bool { toolCalls.contains { $0.status == .succeeded } }

    init(id: UUID = UUID(), role: Role, createdAt: Date = Date(), blocks: [AssistantBlock] = [],
         toolCalls: [AssistantToolCall] = [], attachments: [AssistantFile] = [], replay: AssistantReplay? = nil,
         note: String? = nil, error: String? = nil, model: String? = nil, isInProgress: Bool? = nil) {
        self.id = id
        self.role = role
        self.createdAt = createdAt
        self.blocks = blocks
        self.toolCalls = toolCalls
        self.attachments = attachments
        self.replay = replay
        self.note = note
        self.error = error
        self.model = model
        self.isInProgress = isInProgress
    }

    /// Conversations saved before attachments existed have no `attachments` key.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        blocks = try c.decodeIfPresent([AssistantBlock].self, forKey: .blocks) ?? []
        toolCalls = try c.decodeIfPresent([AssistantToolCall].self, forKey: .toolCalls) ?? []
        attachments = try c.decodeIfPresent([AssistantFile].self, forKey: .attachments) ?? []
        replay = try c.decodeIfPresent(AssistantReplay.self, forKey: .replay)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        isInProgress = try c.decodeIfPresent(Bool.self, forKey: .isInProgress)
        pendingResponse = try? c.decodeIfPresent(AssistantPendingResponse.self, forKey: .pendingResponse)
        pendingCancellation = try c.decodeIfPresent(AssistantPendingResponse.self, forKey: .pendingCancellation)
        pendingTools = try c.decodeIfPresent(AssistantPendingTools.self, forKey: .pendingTools)
        boxURLFingerprint = try c.decodeIfPresent(String.self, forKey: .boxURLFingerprint)
    }

    static func user(_ text: String, attachments: [AssistantFile] = []) -> AssistantMessage {
        let blocks = text.isEmpty ? [] : [AssistantBlock(id: "u0", kind: .text, text: text)]
        return AssistantMessage(role: .user, blocks: blocks, attachments: attachments)
    }

    /// The visible answer: text blocks joined.
    var text: String {
        blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "\n\n")
    }

    func toolCall(id: String) -> AssistantToolCall? {
        toolCalls.first { $0.id == id }
    }

    /// Whether this reply carries anything a provider could replay.
    var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !toolCalls.isEmpty || replay != nil
    }

    /// Whether the reply ended due to a manual stop, background expiration, or process interruption.
    var isStoppedOrInterrupted: Bool {
        error == nil && (note == "已停止" || note == "已中断")
    }

    /// Whether the user can retry this reply directly.
    var isRetryable: Bool {
        if hasContinuation || pendingCancellation != nil { return true }
        return (error != nil || isStoppedOrInterrupted) && !toolCalls.contains { $0.status == .outcomeUnknown }
    }
}

// MARK: - Files

/// A file in a conversation: one the user attached, or one the assistant exported.
/// The bytes live in `AssistantFileStore`, under the conversation's folder.
struct AssistantFile: Identifiable, Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Sent to the model as an image (JPEG).
        case image
        /// Text the model reads: plain text, code, JSON, configuration…
        case text
        /// A PDF; the model reads the text extracted from it.
        case pdf
    }

    let id: UUID
    /// The file name the user sees, and the name it is shared under.
    var name: String
    var kind: Kind
    var mimeType: String
    var byteCount: Int
    /// Characters the model can read (text files and PDFs).
    var textLength: Int?

    init(id: UUID = UUID(), name: String, kind: Kind, mimeType: String, byteCount: Int, textLength: Int? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.textLength = textLength
    }

    /// "12.3 KB"
    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }
}

struct AssistantConversation: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var messages: [AssistantMessage]

    init(id: UUID = UUID(), title: String = "新对话", createdAt: Date = Date(), messages: [AssistantMessage] = []) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.messages = messages
    }

    /// Name the chat before the first request so the navigation bar, history and
    /// any background work all refer to the same conversation, even on failure.
    mutating func appendUserMessage(_ text: String, attachments: [AssistantFile] = [], title preferred: String? = nil) {
        if messages.isEmpty {
            title = Self.makeTitle(text: text, attachment: attachments.first?.name, preferred: preferred)
        }
        messages.append(.user(text, attachments: attachments))
    }

    private static func makeTitle(text: String, attachment: String?, preferred: String?) -> String {
        let supplied = preferred?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var subject = supplied
        if subject.isEmpty {
            // Prefer the first meaningful sentence over a greeting or a long
            // pasted transcript. Keep the original message intact for the model.
            let sentences = text.prefix(512).split { $0.isNewline || "。！？!?".contains($0) }
            for sentence in sentences {
                let candidate = String(sentence)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"^(?:你好|您好)(?:[，,、\s]+|$)"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"^(?:麻烦你?|请你?)?(?:帮我|帮忙)\s*"#, with: "", options: .regularExpression)
                if !candidate.isEmpty {
                    subject = candidate
                    break
                }
            }
            if subject.isEmpty { subject = String(text.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines) }
            if subject.isEmpty { subject = attachment ?? "新对话" }
        }
        let line = subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 30 ? String(line.prefix(30)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// Older saved titles can contain pasted credentials or signed URLs.
    var activityTitle: String {
        let sensitive = #"(?i)(?:https?://\S+\?|sk-[a-z0-9_-]{8,}|bearer\s+\S+|(?:api[_ -]?key|token|password|cookie|密码|密钥)\s*[:=：]\s*\S+)"#
        return title.range(of: sensitive, options: .regularExpression) == nil ? title : "私密对话"
    }

    /// Every file the user attached in this conversation, oldest first.
    var attachments: [AssistantFile] {
        messages.flatMap(\.attachments)
    }

    /// Messages from the last `turns` user turns. Cutting at a user message keeps
    /// every tool call next to its result, which all providers require.
    func recentMessages(turns: Int) -> [AssistantMessage] {
        var seen = 0
        for index in messages.indices.reversed() where messages[index].role == .user {
            seen += 1
            if seen == turns { return Array(messages[index...]) }
        }
        return messages
    }

    /// Recovers a snapshot saved before the app was terminated. Drops incomplete streamed calls,
    /// records interruptions, clears `replay` and `isInProgress`, and marks the reply as `"已中断"`.
    func recoveringInterrupted() -> (conversation: AssistantConversation, changed: Bool) {
        var updated = self
        var changed = false
        for index in updated.messages.indices {
            var message = updated.messages[index]
            if index == updated.messages.count - 1, message.hasContinuation, message.isInProgress == true,
               !message.toolCalls.contains(where: { $0.status == .running || $0.status == .outcomeUnknown }) {
                continue
            }
            let hasUnfinished = message.toolCalls.contains { !$0.status.isFinished }
            guard message.isInProgress == true || hasUnfinished else { continue }
            changed = true

            var droppedIDs = Set<String>()
            var keptCalls: [AssistantToolCall] = []
            for var call in message.toolCalls {
                if call.status == .pending && JSONValue.toolArguments(call.arguments) == nil {
                    droppedIDs.insert(call.id)
                    continue
                }
                call.markInterrupted(cancelledOutput: "操作未执行：任务已中断。")
                keptCalls.append(call)
            }
            message.toolCalls = keptCalls
            if !droppedIDs.isEmpty {
                message.blocks.removeAll { $0.kind == .toolCall && droppedIDs.contains($0.text) }
            }
            message.replay = nil
            message.pendingTools = nil
            message.pendingResponse = nil
            message.isInProgress = nil
            if message.note == nil && message.error == nil {
                message.note = "已中断"
            }
            updated.messages[index] = message
        }
        return (updated, changed)
    }
}

// MARK: - Export

extension AssistantConversation {
    /// The conversation as a Markdown document, for sharing. `toolTitle` names a tool
    /// for people ("读取数据" for `read_data`).
    func markdown(toolTitle: (String) -> String = { $0 }, exportedAt: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var lines = ["# \(title)", "", "> 导出自 Relay AI 助手 · \(formatter.string(from: exportedAt))", ""]
        for message in messages {
            switch message.role {
            case .user:
                lines.append("## 我 · \(formatter.string(from: message.createdAt))")
                lines.append("")
                if !message.attachments.isEmpty {
                    lines.append("附件：" + message.attachments.map { "`\($0.name)`" }.joined(separator: "、"))
                    lines.append("")
                }
                if !message.text.isEmpty {
                    lines.append(message.text)
                    lines.append("")
                }
            case .assistant:
                var body: [String] = []
                for block in message.blocks {
                    switch block.kind {
                    case .text:
                        let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { body.append(text) }
                    case .thinking:
                        continue
                    case .toolCall:
                        guard let call = message.toolCall(id: block.text) else { continue }
                        var line = "> 🔧 \(toolTitle(call.name))"
                        switch call.status {
                        case .succeeded: line += " · 完成"
                        case .failed: line += " · 失败"
                        case .denied: line += " · 已拒绝"
                        case .outcomeUnknown: line += " · 结果待核实"
                        case .cancelled, .pending, .awaitingApproval, .running: line += " · 未完成"
                        }
                        if let file = call.file { line += " · 文件 `\(file.name)`" }
                        body.append(line)
                    }
                }
                if let note = message.note { body.append("> \(note)") }
                if let error = message.error { body.append("> ⚠️ \(error)") }
                guard !body.isEmpty else { continue }
                lines.append("## 助手\(message.model.map { " · \($0)" } ?? "")")
                lines.append("")
                lines.append(body.joined(separator: "\n\n"))
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}
