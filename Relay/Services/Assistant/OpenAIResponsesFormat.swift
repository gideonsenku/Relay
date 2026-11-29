//
//  OpenAIResponsesFormat.swift
//  Relay
//
//  OpenAI Responses API (`POST /v1/responses`) request building and stream parsing.
//  The conversation is kept client-side and replayed as input items each turn.
//  Foundation-only.
//

import Foundation

enum OpenAIResponsesFormat {
    static func body(for request: LLMRequest) -> JSONValue {
        let endpoint = request.endpoint
        var body: [String: JSONValue] = [
            "model": .string(endpoint.model),
            "input": .array(input(request.messages, attachments: request.attachments)),
        ]
        if request.stream { body["stream"] = true }
        if !request.system.isEmpty { body["instructions"] = .string(request.system) }
        if let maxTokens = endpoint.maxOutputTokens {
            body["max_output_tokens"] = .number(Double(maxTokens))
        }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "type": "function",
                    "name": .string(tool.name),
                    "description": .string(tool.description),
                    "parameters": tool.parameters,
                    // Responses tools are strict by default, which requires every
                    // property to be required; these schemas have optional ones.
                    "strict": false,
                ]
            })
        }
        if endpoint.showThinking {
            body["reasoning"] = ["summary": "auto"]
        }
        return .object(body)
    }

    static func input(_ transcript: [AssistantMessage], attachments: [UUID: LLMAttachmentContent] = [:]) -> [JSONValue] {
        var items: [JSONValue] = []
        for message in transcript {
            switch message.role {
            case .user:
                let content = LLMAttachments.userContent(message, attachments: attachments)
                if content.images.isEmpty {
                    if !content.text.isEmpty { items.append(["role": "user", "content": .string(content.text)]) }
                } else {
                    var parts: [JSONValue] = []
                    if !content.text.isEmpty { parts.append(["type": "input_text", "text": .string(content.text)]) }
                    for image in content.images {
                        parts.append(["type": "input_image", "image_url": .string(image.dataURL)])
                    }
                    items.append(["role": "user", "content": .array(parts)])
                }
            case .assistant:
                let output = assistantItems(message)
                guard !output.isEmpty else { continue }
                items += output
                let callIDs = Set(output.compactMap { $0["type"]?.stringValue == "function_call" ? $0["call_id"]?.stringValue : nil })
                for call in message.toolCalls where callIDs.contains(call.id) {
                    items.append([
                        "type": "function_call_output",
                        "call_id": .string(call.id),
                        "output": .string(call.outputForModel),
                    ])
                }
            }
        }
        return items
    }

    private static func assistantItems(_ message: AssistantMessage) -> [JSONValue] {
        if let replay = message.replay, replay.style == .openAIResponses, let items = replay.payload.arrayValue {
            return items
        }
        var items: [JSONValue] = []
        for block in message.blocks {
            switch block.kind {
            case .text:
                guard !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                items.append([
                    "type": "message",
                    "role": "assistant",
                    "content": [["type": "output_text", "text": .string(block.text)]],
                ])
            case .thinking:
                continue
            case .toolCall:
                guard let call = message.toolCall(id: block.text), call.status.isFinished else { continue }
                items.append([
                    "type": "function_call",
                    "call_id": .string(call.id),
                    "name": .string(call.name),
                    "arguments": .string(OpenAIChatFormat.argumentsText(call.arguments)),
                ])
            }
        }
        return items
    }
}

// MARK: - Stream

final class OpenAIResponsesAccumulator: LLMResponseAccumulator {
    /// Finished output items by `output_index`.
    private var items: [Int: JSONValue] = [:]
    /// The final `response.output`, when the stream carried it.
    private var finalOutput: [JSONValue]?
    private var status: String?
    private var incompleteReason: String?
    private var model: String?
    /// call_id by item id, for argument deltas.
    private var callIDs: [String: String] = [:]

    func consume(event: String?, data: String) throws -> [LLMStreamEvent] {
        guard let json = try? JSONValue.parse(data) else { return [] }
        let type = json["type"]?.stringValue ?? event ?? ""
        switch type {
        case "response.created", "response.in_progress":
            if let model = json["response"]?["model"]?.stringValue { self.model = model }
            return []

        case "response.output_item.added":
            guard let item = json["item"], item["type"]?.stringValue == "function_call" else { return [] }
            let callID = item["call_id"]?.stringValue ?? item["id"]?.stringValue ?? UUID().uuidString
            if let itemID = item["id"]?.stringValue { callIDs[itemID] = callID }
            return [.toolCallStarted(id: callID, name: item["name"]?.stringValue ?? "")]

        case "response.output_text.delta":
            let text = json["delta"]?.stringValue ?? ""
            return text.isEmpty ? [] : [.textDelta(text)]

        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            let text = json["delta"]?.stringValue ?? ""
            return text.isEmpty ? [] : [.thinkingDelta(text)]

        case "response.reasoning_summary_part.done":
            return [.thinkingDelta("\n\n")]

        case "response.function_call_arguments.delta":
            let delta = json["delta"]?.stringValue ?? ""
            guard let itemID = json["item_id"]?.stringValue, let callID = callIDs[itemID], !delta.isEmpty else { return [] }
            return [.toolCallArgumentsDelta(id: callID, delta: delta)]

        case "response.output_item.done":
            if let index = json["output_index"]?.numberValue.map(Int.init), let item = json["item"] {
                items[index] = item
            }
            return []

        case "response.completed", "response.incomplete":
            absorb(response: json["response"])
            return []

        case "response.failed":
            let response = json["response"]
            throw LLMError.stream(response.flatMap { LLMErrorText.message(in: $0) } ?? "模型服务出错")

        case "error":
            throw LLMError.stream(LLMErrorText.message(in: json) ?? json["message"]?.stringValue ?? "模型服务出错")

        default:
            return []
        }
    }

    private func absorb(response: JSONValue?) {
        guard let response else { return }
        status = response["status"]?.stringValue ?? status
        incompleteReason = response["incomplete_details"]?["reason"]?.stringValue ?? incompleteReason
        if let model = response["model"]?.stringValue { self.model = model }
        if let output = response["output"]?.arrayValue, !output.isEmpty { finalOutput = output }
    }

    func consumeComplete(_ json: JSONValue) throws -> [LLMStreamEvent] {
        if json["status"]?.stringValue == "failed" {
            throw LLMError.stream(LLMErrorText.message(in: json) ?? "模型服务出错")
        }
        absorb(response: json)
        return []
    }

    func finish() throws -> LLMTurnResult {
        let output = finalOutput ?? items.keys.sorted().compactMap { items[$0] }
        var builder = LLMBlockBuilder()
        var calls: [AssistantToolCall] = []
        var refusal: String?
        let truncated = status == "incomplete" && incompleteReason == "max_output_tokens"

        for item in output {
            switch item["type"]?.stringValue {
            case "reasoning":
                let summary = (item["summary"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
                builder.append(.thinking, summary.joined(separator: "\n\n"))
            case "message":
                for part in item["content"]?.arrayValue ?? [] {
                    switch part["type"]?.stringValue {
                    case "output_text": builder.append(.text, part["text"]?.stringValue ?? "")
                    case "refusal": refusal = part["refusal"]?.stringValue ?? refusal
                    default: break
                    }
                }
            case "function_call":
                guard !truncated, let name = item["name"]?.stringValue else { continue }
                let id = item["call_id"]?.stringValue ?? item["id"]?.stringValue ?? UUID().uuidString
                let arguments = OpenAIChatFormat.argumentsText(item["arguments"]?.stringValue ?? "")
                calls.append(AssistantToolCall(id: id, name: name, arguments: arguments))
                builder.toolCall(id)
            default:
                continue
            }
        }

        let reason: LLMStopReason
        if truncated {
            reason = .maxTokens
        } else if incompleteReason == "content_filter" || refusal != nil {
            reason = .refusal(refusal)
        } else if !calls.isEmpty {
            reason = .toolUse
        } else if let incompleteReason {
            reason = .other(incompleteReason)
        } else {
            reason = .endTurn
        }

        if builder.blocks.isEmpty && calls.isEmpty, case .endTurn = reason {
            throw LLMError.emptyResponse
        }
        // A truncated turn's half-written calls are dropped, so are its items.
        let replayItems = truncated ? output.filter { $0["type"]?.stringValue == "message" } : output
        return LLMTurnResult(
            blocks: builder.blocks,
            toolCalls: calls,
            replay: replayItems.isEmpty ? nil : AssistantReplay(style: .openAIResponses, payload: .array(replayItems)),
            stopReason: reason,
            model: model
        )
    }
}
