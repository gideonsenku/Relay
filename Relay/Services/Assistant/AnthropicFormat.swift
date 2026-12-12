//
//  AnthropicFormat.swift
//  Relay
//
//  Anthropic Messages API (`POST /v1/messages`) request building and stream parsing.
//  Foundation-only.
//

import Foundation

enum AnthropicFormat {
    /// Models that accept server-side refusal fallbacks (`fallbacks: "default"`).
    private static let fallbackModels: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    /// Fallbacks and caching are Anthropic API features; a compatible third-party
    /// service may reject the extra fields, so they are only sent to the official API.
    private static func usesFallbacks(_ request: LLMRequest, official: Bool) -> Bool {
        official && fallbackModels.contains(request.endpoint.model)
    }

    static func betaHeader(for request: LLMRequest, official: Bool) -> String? {
        usesFallbacks(request, official: official) ? fallbackBeta : nil
    }

    static func body(for request: LLMRequest, official: Bool) -> JSONValue {
        let endpoint = request.endpoint
        var body: [String: JSONValue] = [
            "model": .string(endpoint.model),
            "max_tokens": .number(Double(endpoint.maxOutputTokens ?? LLMEndpoint.defaultAnthropicMaxTokens)),
            "messages": .array(messages(request.messages, attachments: request.attachments)),
        ]
        if request.stream { body["stream"] = true }
        if !request.system.isEmpty { body["system"] = .string(request.system) }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "name": .string(tool.name),
                    "description": .string(tool.description),
                    "input_schema": tool.parameters,
                ]
            })
        }
        if endpoint.showThinking {
            body["thinking"] = ["type": "adaptive", "display": "summarized"]
        }
        if official {
            // Caches the whole prefix up to the last message: a tool loop resends it
            // on every step.
            body["cache_control"] = ["type": "ephemeral"]
        }
        if usesFallbacks(request, official: official) {
            body["fallbacks"] = "default"
        }
        return .object(body)
    }

    /// The transcript as Anthropic messages. Every `tool_use` is followed by its
    /// `tool_result` in the next user message, and consecutive same-role messages are
    /// merged so the roles alternate.
    static func messages(_ transcript: [AssistantMessage], attachments: [UUID: LLMAttachmentContent] = [:]) -> [JSONValue] {
        var result: [(role: String, content: [JSONValue])] = []

        func append(_ role: String, _ content: [JSONValue]) {
            guard !content.isEmpty else { return }
            if let last = result.indices.last, result[last].role == role {
                result[last].content += content
            } else {
                result.append((role, content))
            }
        }

        for message in transcript {
            switch message.role {
            case .user:
                // Images first: Anthropic's guidance for image-then-question prompts.
                let content = LLMAttachments.userContent(message, attachments: attachments)
                var blocks: [JSONValue] = content.images.map { image in
                    ["type": "image", "source": ["type": "base64", "media_type": .string(image.mediaType), "data": .string(image.base64)]]
                }
                if !content.text.isEmpty { blocks.append(["type": "text", "text": .string(content.text)]) }
                append("user", blocks)
            case .assistant:
                let content = assistantContent(message)
                guard !content.isEmpty else { continue }
                append("assistant", content)
                let usedIDs = Set(content.compactMap { $0["type"]?.stringValue == "tool_use" ? $0["id"]?.stringValue : nil })
                let results: [JSONValue] = message.toolCalls.filter { usedIDs.contains($0.id) }.map { call in
                    var block: [String: JSONValue] = [
                        "type": "tool_result",
                        "tool_use_id": .string(call.id),
                        "content": .string(call.outputForModel),
                    ]
                    if call.isError { block["is_error"] = true }
                    return .object(block)
                }
                append("user", results)
            }
        }
        return result.map { ["role": .string($0.role), "content": .array($0.content)] }
    }

    private static func assistantContent(_ message: AssistantMessage) -> [JSONValue] {
        if let replay = message.replay, replay.style == .anthropic, let blocks = replay.payload.arrayValue {
            return blocks
        }
        // Rebuilt from the neutral transcript (another protocol produced it). Thinking
        // is dropped: it is only valid on the model that wrote it.
        var content: [JSONValue] = []
        for block in message.blocks {
            switch block.kind {
            case .text:
                let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { content.append(["type": "text", "text": .string(block.text)]) }
            case .thinking:
                continue
            case .toolCall:
                guard let call = message.toolCall(id: block.text), call.status.isFinished else { continue }
                let input = JSONValue.toolArguments(call.arguments) ?? [:]
                content.append(["type": "tool_use", "id": .string(call.id), "name": .string(call.name), "input": .object(input)])
            }
        }
        return content
    }
}

// MARK: - Stream

/// Accumulates `message_start` … `message_stop` into a turn result.
final class AnthropicAccumulator: LLMResponseAccumulator {
    /// A content block as received, plus the deltas applied to it.
    private struct Block {
        var raw: [String: JSONValue]
        var text = ""
        var thinking = ""
        var signature = ""
        var partialJSON = ""

        var type: String { raw["type"]?.stringValue ?? "" }
    }

    private var blocks: [Int: Block] = [:]
    private var order: [Int] = []
    private var stopReason: String?
    private var stopDetails: JSONValue?
    private var model: String?

    var hasFinishedTurn: Bool { stopReason != nil }

    func consume(event: String?, data: String) throws -> [LLMStreamEvent] {
        guard let json = try? JSONValue.parse(data) else { return [] }
        let type = json["type"]?.stringValue ?? event ?? ""
        switch type {
        case "message_start":
            model = json["message"]?["model"]?.stringValue ?? model
            return []

        case "content_block_start":
            guard let index = json["index"]?.numberValue.map(Int.init),
                  let raw = json["content_block"]?.objectValue else { return [] }
            var block = Block(raw: raw)
            var events: [LLMStreamEvent] = []
            switch block.type {
            case "text":
                block.text = raw["text"]?.stringValue ?? ""
                if !block.text.isEmpty { events.append(.textDelta(block.text)) }
            case "thinking":
                block.thinking = raw["thinking"]?.stringValue ?? ""
                block.signature = raw["signature"]?.stringValue ?? ""
                if !block.thinking.isEmpty { events.append(.thinkingDelta(block.thinking)) }
            case "tool_use":
                let id = raw["id"]?.stringValue ?? "toolu_\(index)"
                block.raw["id"] = .string(id)
                events.append(.toolCallStarted(id: id, name: raw["name"]?.stringValue ?? ""))
            default:
                break
            }
            if blocks[index] == nil { order.append(index) }
            blocks[index] = block
            return events

        case "content_block_delta":
            guard let index = json["index"]?.numberValue.map(Int.init), var block = blocks[index],
                  let delta = json["delta"] else { return [] }
            var events: [LLMStreamEvent] = []
            switch delta["type"]?.stringValue {
            case "text_delta":
                let text = delta["text"]?.stringValue ?? ""
                block.text += text
                if !text.isEmpty { events.append(.textDelta(text)) }
            case "thinking_delta":
                let text = delta["thinking"]?.stringValue ?? ""
                block.thinking += text
                if !text.isEmpty { events.append(.thinkingDelta(text)) }
            case "signature_delta":
                block.signature += delta["signature"]?.stringValue ?? ""
            case "input_json_delta":
                let partial = delta["partial_json"]?.stringValue ?? ""
                block.partialJSON += partial
                if let id = block.raw["id"]?.stringValue, !partial.isEmpty {
                    events.append(.toolCallArgumentsDelta(id: id, delta: partial))
                }
            default:
                break
            }
            blocks[index] = block
            return events

        case "message_delta":
            if let reason = json["delta"]?["stop_reason"]?.stringValue { stopReason = reason }
            if let details = json["delta"]?["stop_details"], !details.isNull { stopDetails = details }
            return []

        case "error":
            throw LLMError.stream(LLMErrorText.message(in: json) ?? "模型服务出错")

        default:
            // ping, content_block_stop, message_stop
            return []
        }
    }

    func consumeComplete(_ json: JSONValue) throws -> [LLMStreamEvent] {
        model = json["model"]?.stringValue
        stopReason = json["stop_reason"]?.stringValue
        stopDetails = json["stop_details"]
        var events: [LLMStreamEvent] = []
        for (index, value) in (json["content"]?.arrayValue ?? []).enumerated() {
            guard let raw = value.objectValue else { continue }
            var block = Block(raw: raw)
            switch block.type {
            case "text":
                block.text = raw["text"]?.stringValue ?? ""
                events.append(.textDelta(block.text))
            case "thinking":
                block.thinking = raw["thinking"]?.stringValue ?? ""
                block.signature = raw["signature"]?.stringValue ?? ""
                events.append(.thinkingDelta(block.thinking))
            case "tool_use":
                block.partialJSON = raw["input"]?.compactJSONText ?? "{}"
            default:
                break
            }
            order.append(index)
            blocks[index] = block
        }
        return events
    }

    func finish() throws -> LLMTurnResult {
        // Raw blocks as they must be echoed back: thinking with its signature,
        // tool_use with its parsed input, anything unknown exactly as received.
        var finished: [(raw: [String: JSONValue], block: Block)] = []
        for index in order {
            guard let block = blocks[index] else { continue }
            var raw = block.raw
            switch block.type {
            case "text":
                raw["text"] = .string(block.text)
                raw["citations"] = nil
            case "thinking":
                raw["thinking"] = .string(block.thinking)
                raw["signature"] = .string(block.signature)
            case "tool_use":
                let trimmed = block.partialJSON.trimmingCharacters(in: .whitespacesAndNewlines)
                raw["input"] = trimmed.isEmpty ? .object([:]) : ((try? JSONValue.parse(trimmed)) ?? .object([:]))
            default:
                break
            }
            finished.append((raw, block))
        }

        // After a server-side fallback, only text survives from before the boundary
        // (the declined attempt's thinking and tool calls must not be echoed or run).
        let boundary = finished.lastIndex { $0.block.type == "fallback" }
        var kept: [(raw: [String: JSONValue], block: Block)] = []
        for (offset, entry) in finished.enumerated() {
            if let boundary, offset < boundary, entry.block.type != "text", entry.block.type != "fallback" { continue }
            kept.append(entry)
        }

        let refused = stopReason == "refusal"
        let truncated = stopReason == "max_tokens"
        var builder = LLMBlockBuilder()
        var calls: [AssistantToolCall] = []
        var payload: [JSONValue] = []
        for entry in kept {
            switch entry.block.type {
            case "text":
                builder.append(.text, entry.block.text)
                if !entry.block.text.isEmpty { payload.append(.object(entry.raw)) }
            case "thinking":
                builder.append(.thinking, entry.block.thinking)
                if !refused { payload.append(.object(entry.raw)) }
            case "tool_use":
                // A cut-off or refused turn has no results to pair a call with.
                guard !refused, !truncated else { continue }
                let id = entry.raw["id"]?.stringValue ?? UUID().uuidString
                let arguments = entry.raw["input"]?.compactJSONText ?? "{}"
                calls.append(AssistantToolCall(id: id, name: entry.raw["name"]?.stringValue ?? "", arguments: arguments))
                builder.toolCall(id)
                payload.append(.object(entry.raw))
            default:
                if !refused { payload.append(.object(entry.raw)) }
            }
        }

        let reason: LLMStopReason
        switch stopReason {
        case "tool_use"?: reason = calls.isEmpty ? .endTurn : .toolUse
        case "max_tokens"?, "model_context_window_exceeded"?: reason = .maxTokens
        case "refusal"?:
            let explanation = stopDetails?["explanation"]?.stringValue ?? stopDetails?["category"]?.stringValue
            reason = .refusal(explanation)
        case "end_turn"?, "stop_sequence"?, nil: reason = calls.isEmpty ? .endTurn : .toolUse
        case let other?: reason = calls.isEmpty ? .other(other) : .toolUse
        }

        if builder.blocks.isEmpty && calls.isEmpty && !refused && payload.isEmpty {
            throw LLMError.emptyResponse
        }
        return LLMTurnResult(
            blocks: builder.blocks,
            toolCalls: calls,
            replay: payload.isEmpty ? nil : AssistantReplay(style: .anthropic, payload: .array(payload)),
            stopReason: reason,
            model: model
        )
    }
}
