//
//  OpenAIChatFormat.swift
//  Relay
//
//  OpenAI Chat Completions (`POST /v1/chat/completions`) request building and stream
//  parsing — the format most third-party vendors implement. Foundation-only.
//

import Foundation

enum OpenAIChatFormat {
    static func body(for request: LLMRequest) -> JSONValue {
        let endpoint = request.endpoint
        var body: [String: JSONValue] = [
            "model": .string(endpoint.model),
            "messages": .array(messages(request.messages, system: request.system, attachments: request.attachments)),
        ]
        if request.stream { body["stream"] = true }
        if let maxTokens = endpoint.maxOutputTokens {
            body["max_tokens"] = .number(Double(maxTokens))
        }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parameters": tool.parameters,
                    ],
                ]
            })
        }
        // No reasoning parameter: non-reasoning models reject one, and servers that
        // think aloud stream `reasoning_content` on their own.
        return .object(body)
    }

    static func messages(_ transcript: [AssistantMessage], system: String,
                         attachments: [UUID: LLMAttachmentContent] = [:]) -> [JSONValue] {
        var result: [JSONValue] = []
        if !system.isEmpty { result.append(["role": "system", "content": .string(system)]) }

        for message in transcript {
            switch message.role {
            case .user:
                let content = LLMAttachments.userContent(message, attachments: attachments)
                if content.images.isEmpty {
                    if !content.text.isEmpty { result.append(["role": "user", "content": .string(content.text)]) }
                } else {
                    // Plain text stays a string: the form every compatible service accepts.
                    var parts: [JSONValue] = []
                    if !content.text.isEmpty { parts.append(["type": "text", "text": .string(content.text)]) }
                    for image in content.images {
                        parts.append(["type": "image_url", "image_url": ["url": .string(image.dataURL)]])
                    }
                    result.append(["role": "user", "content": .array(parts)])
                }
            case .assistant:
                let calls = message.toolCalls.filter { $0.status.isFinished }
                let text = message.text
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !calls.isEmpty else { continue }
                var entry: [String: JSONValue] = ["role": "assistant"]
                entry["content"] = text.isEmpty && !calls.isEmpty ? .null : .string(text)
                if !calls.isEmpty {
                    entry["tool_calls"] = .array(calls.map { call in
                        [
                            "id": .string(call.id),
                            "type": "function",
                            "function": ["name": .string(call.name), "arguments": .string(argumentsText(call.arguments))],
                        ]
                    })
                }
                // Servers that stream `reasoning_content` (DeepSeek and others) expect it
                // back on tool-call turns; servers that never send it never see it.
                if let replay = message.replay, replay.style == .openAIChat,
                   let reasoning = replay.payload["reasoning_content"]?.stringValue, !reasoning.isEmpty {
                    entry["reasoning_content"] = .string(reasoning)
                }
                result.append(.object(entry))
                for call in calls {
                    result.append([
                        "role": "tool",
                        "tool_call_id": .string(call.id),
                        "content": .string(call.outputForModel),
                    ])
                }
            }
        }
        return result
    }

    /// Arguments must be a JSON object text; an empty string is rejected by some servers.
    static func argumentsText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "{}" : trimmed
    }
}

// MARK: - Stream

final class OpenAIChatAccumulator: LLMResponseAccumulator {
    private struct PendingCall {
        var id: String
        var name: String
        var arguments: String
        var announced: Bool
    }

    private var builder = LLMBlockBuilder()
    private var reasoning = ""
    private var calls: [Int: PendingCall] = [:]
    private var callOrder: [Int] = []
    private var finishReason: String?
    private var model: String?
    private var refusal = ""

    var hasFinishedTurn: Bool { finishReason != nil }

    func consume(event: String?, data: String) throws -> [LLMStreamEvent] {
        guard let json = try? JSONValue.parse(data) else { return [] }
        if json["error"] != nil {
            throw LLMError.stream(LLMErrorText.message(in: json) ?? "模型服务出错")
        }
        if let model = json["model"]?.stringValue, !model.isEmpty { self.model = model }
        var events: [LLMStreamEvent] = []
        for choice in json["choices"]?.arrayValue ?? [] {
            if let reason = choice["finish_reason"]?.stringValue { finishReason = reason }
            guard let delta = choice["delta"] ?? choice["message"] else { continue }
            events += apply(delta: delta)
        }
        return events
    }

    func consumeComplete(_ json: JSONValue) throws -> [LLMStreamEvent] {
        if let model = json["model"]?.stringValue { self.model = model }
        guard let choice = json["choices"]?.arrayValue?.first else { return [] }
        finishReason = choice["finish_reason"]?.stringValue
        guard let message = choice["message"] else { return [] }
        return apply(delta: message)
    }

    private func apply(delta: JSONValue) -> [LLMStreamEvent] {
        var events: [LLMStreamEvent] = []
        // `reasoning_content` (DeepSeek, Qwen, Kimi) or `reasoning` (OpenRouter, vLLM).
        if let thinking = (delta["reasoning_content"] ?? delta["reasoning"])?.stringValue, !thinking.isEmpty {
            reasoning += thinking
            builder.append(.thinking, thinking)
            events.append(.thinkingDelta(thinking))
        }
        if let text = delta["content"]?.stringValue, !text.isEmpty {
            builder.append(.text, text)
            events.append(.textDelta(text))
        }
        if let text = delta["refusal"]?.stringValue, !text.isEmpty {
            refusal += text
        }
        for (position, entry) in (delta["tool_calls"]?.arrayValue ?? []).enumerated() {
            let index = entry["index"]?.numberValue.map(Int.init) ?? position
            var call = calls[index] ?? PendingCall(id: "", name: "", arguments: "", announced: false)
            if calls[index] == nil { callOrder.append(index) }
            if call.id.isEmpty, let id = entry["id"]?.stringValue, !id.isEmpty { call.id = id }
            if let name = entry["function"]?["name"]?.stringValue, !name.isEmpty {
                // Most servers send the whole name once; some repeat it on every chunk,
                // a few split it into fragments.
                if call.name.isEmpty || name.hasPrefix(call.name) {
                    call.name = name
                } else {
                    call.name += name
                }
            }
            if let arguments = entry["function"]?["arguments"] {
                // Usually a text fragment; some servers send the parsed object.
                let piece = arguments.stringValue ?? arguments.compactJSONText
                call.arguments += piece
                if call.announced, !piece.isEmpty { events.append(.toolCallArgumentsDelta(id: call.id, delta: piece)) }
            }
            if !call.announced, !call.name.isEmpty {
                if call.id.isEmpty { call.id = "call_\(index)_\(UUID().uuidString.prefix(8))" }
                call.announced = true
                builder.toolCall(call.id)
                events.append(.toolCallStarted(id: call.id, name: call.name))
            }
            calls[index] = call
        }
        return events
    }

    func finish() throws -> LLMTurnResult {
        let truncated = finishReason == "length"
        let toolCalls: [AssistantToolCall] = truncated ? [] : callOrder.compactMap { index in
            guard let call = calls[index], !call.name.isEmpty else { return nil }
            return AssistantToolCall(id: call.id, name: call.name, arguments: OpenAIChatFormat.argumentsText(call.arguments))
        }
        let blocks = truncated ? builder.blocks.filter { $0.kind != .toolCall } : builder.blocks

        let reason: LLMStopReason
        if finishReason == "length" {
            reason = .maxTokens
        } else if finishReason == "content_filter" || !refusal.isEmpty {
            reason = .refusal(refusal.isEmpty ? nil : refusal)
        } else if !toolCalls.isEmpty {
            // Some servers end a tool-call turn with "stop".
            reason = .toolUse
        } else if let finishReason, !["stop", "tool_calls", "function_call", "eos"].contains(finishReason) {
            reason = .other(finishReason)
        } else {
            reason = .endTurn
        }

        if blocks.isEmpty && toolCalls.isEmpty, case .endTurn = reason {
            throw LLMError.emptyResponse
        }
        let replay = reasoning.isEmpty ? nil : AssistantReplay(style: .openAIChat, payload: ["reasoning_content": .string(reasoning)])
        return LLMTurnResult(blocks: blocks, toolCalls: toolCalls, replay: replay, stopReason: reason, model: model)
    }
}
