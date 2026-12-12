//
//  main.swift
//  Assistant layer tests: endpoint URLs, the three wire formats (request bodies,
//  history replay, stream parsing) and the Markdown parser.
//  Run `Tools/AssistantTests/run.sh`.
//

import Foundation

// MARK: - Minimal test runner

var failures = 0
var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("  ✗ \(message)  (\(URL(fileURLWithPath: "\(file)").lastPathComponent):\(line))")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, file: StaticString = #file, line: UInt = #line) {
    check(actual == expected, "\(message): expected \(expected), got \(actual)", file: file, line: line)
}

func suite(_ name: String, _ body: () throws -> Void) {
    print("• \(name)")
    do { try body() } catch { failures += 1; print("  ✗ threw \(error)") }
}

func json(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

func endpoint(_ style: AssistantAPIStyle, base: String = "", model: String = "m") -> LLMEndpoint {
    LLMEndpoint(style: style, baseURL: base, apiKey: "k", model: model, maxOutputTokens: nil,
                showThinking: false, anthropicVersion: LLMEndpoint.defaultAnthropicVersion)
}

/// Feeds SSE `data:` payloads (and optional event names) to an accumulator.
func feed(_ accumulator: LLMResponseAccumulator, _ events: [(String?, String)]) throws -> [LLMStreamEvent] {
    var out: [LLMStreamEvent] = []
    for (event, data) in events { out += try accumulator.consume(event: event, data: data) }
    return out
}

func texts(_ events: [LLMStreamEvent]) -> String {
    events.compactMap { if case .textDelta(let t) = $0 { return t } else { return nil } }.joined()
}

// MARK: - URLs

suite("Endpoint URLs") {
    func url(_ base: String, _ style: AssistantAPIStyle, _ target: LLMURL.Target = .generate) -> String {
        (try? LLMURL.resolve(base: base, style: style, target: target).absoluteString) ?? "invalid"
    }
    expectEqual(url("https://api.openai.com/v1", .openAIChat), "https://api.openai.com/v1/chat/completions", "versioned OpenAI root")
    expectEqual(url("https://api.deepseek.com", .openAIChat), "https://api.deepseek.com/v1/chat/completions", "bare host gets /v1")
    expectEqual(url("api.deepseek.com/", .openAIChat), "https://api.deepseek.com/v1/chat/completions", "scheme and slash normalized")
    expectEqual(url("https://ark.cn-beijing.volces.com/api/v3", .openAIChat), "https://ark.cn-beijing.volces.com/api/v3/chat/completions", "custom version path kept")
    expectEqual(url("https://api.openai.com/v1/", .openAIResponses), "https://api.openai.com/v1/responses", "responses endpoint")
    expectEqual(url("https://api.anthropic.com", .anthropic), "https://api.anthropic.com/v1/messages", "anthropic bare host")
    expectEqual(url("https://api.anthropic.com/v1", .anthropic), "https://api.anthropic.com/v1/messages", "anthropic /v1 not doubled")
    expectEqual(url("https://proxy.example.com/anthropic", .anthropic), "https://proxy.example.com/anthropic/v1/messages", "anthropic proxy path")
    expectEqual(url("https://x.example/openai/chat/completions", .openAIChat), "https://x.example/openai/chat/completions", "full endpoint kept")
    expectEqual(url("https://x.example/openai/chat/completions", .openAIChat, .models), "https://x.example/openai/models", "models next to a full endpoint")
    expectEqual(url("", .openAIChat), "https://api.openai.com/v1/chat/completions", "empty base uses default")
    expectEqual(url("", .anthropic, .models), "https://api.anthropic.com/v1/models", "anthropic models")
    expectEqual(url("http://192.168.1.5:8080", .openAIChat), "http://192.168.1.5:8080/v1/chat/completions", "LAN http with port")
    expectEqual(url("ftp://x.example", .openAIChat), "invalid", "non-http scheme rejected")
    check(LLMURL.isOfficialAnthropic(URL(string: "https://api.anthropic.com/v1/messages")!), "official host detected")
    check(!LLMURL.isOfficialAnthropic(URL(string: "https://proxy.example.com/v1/messages")!), "proxy is not official")
}

// MARK: - Anthropic

suite("Anthropic request body") {
    var official = LLMRequest(endpoint: endpoint(.anthropic, model: "claude-opus-5-5"), system: "sys",
                              messages: [.user("hi")], tools: [LLMToolSpec(name: "t", description: "d", parameters: ["type": "object"])])
    let body = AnthropicFormat.body(for: official, official: true)
    expectEqual(body["max_tokens"], .number(64000), "default max_tokens for streaming")
    expectEqual(body["stream"], .bool(true), "streams")
    expectEqual(body["fallbacks"], .string("default"), "fallbacks on official API for opus 5.5")
    expectEqual(body["cache_control"], ["type": "ephemeral"], "top-level cache on official API")
    check(body["temperature"] == nil, "no temperature (rejected on 2026-10-21)")
    check(body["thinking"] == nil, "thinking omitted unless asked")
    expectEqual(body["tools"]?.arrayValue?.first?["input_schema"], ["type": "object"], "tool schema as input_schema")
    expectEqual(AnthropicFormat.betaHeader(for: official, official: true), AnthropicFormat.fallbackBeta, "fallback beta header")

    let proxied = AnthropicFormat.body(for: official, official: false)
    check(proxied["fallbacks"] == nil && proxied["cache_control"] == nil, "no Anthropic-only fields on a compatible service")
    check(AnthropicFormat.betaHeader(for: official, official: false) == nil, "no beta header on a compatible service")

    official = LLMRequest(endpoint: endpoint(.anthropic, model: "claude-haiku-5-5"), system: "", messages: [.user("hi")], tools: [])
    check(AnthropicFormat.body(for: official, official: true)["fallbacks"] == nil, "no fallbacks for models without them")
    var thinking = endpoint(.anthropic)
    thinking.showThinking = true
    thinking.maxOutputTokens = 8000
    let withThinking = AnthropicFormat.body(for: LLMRequest(endpoint: thinking, system: "", messages: [], tools: []), official: false)
    expectEqual(withThinking["thinking"], ["type": "adaptive", "display": "summarized"], "summarized adaptive thinking")
    expectEqual(withThinking["max_tokens"], .number(8000), "configured max_tokens")
}

suite("Anthropic stream with thinking and a tool call") {
    let acc = AnthropicAccumulator()
    let events = try feed(acc, [
        ("message_start", #"{"type":"message_start","message":{"id":"msg_1","model":"claude-opus-5-5","content":[]}}"#),
        ("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Let me look."}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig=="}}"#),
        ("content_block_stop", #"{"type":"content_block_stop","index":0}"#),
        ("ping", #"{"type":"ping"}"#),
        ("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"查一下"}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"。"}}"#),
        ("content_block_stop", #"{"type":"content_block_stop","index":1}"#),
        ("content_block_start", #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"get_app","input":{}}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"app_"}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"id\":\"jd\"}"}}"#),
        ("content_block_stop", #"{"type":"content_block_stop","index":2}"#),
        ("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":40}}"#),
        ("message_stop", #"{"type":"message_stop"}"#),
    ])
    expectEqual(texts(events), "查一下。", "text deltas streamed")
    check(events.contains { if case .toolCallStarted("toolu_1", "get_app") = $0 { return true }; return false }, "tool call announced")
    let result = try acc.finish()
    expectEqual(result.stopReason, .toolUse, "stops for tool use")
    expectEqual(result.model, "claude-opus-5-5", "model recorded")
    expectEqual(result.blocks.map(\.kind), [.thinking, .text, .toolCall], "block order")
    expectEqual(result.blocks.map(\.id), ["b0", "b1", "b2"], "block ids match the streamed draft")
    expectEqual(result.toolCalls.first?.arguments, #"{"app_id":"jd"}"#, "arguments assembled")
    let payload = result.replay?.payload.arrayValue ?? []
    expectEqual(payload.first?["signature"], .string("sig=="), "thinking keeps its signature for replay")
    expectEqual(payload.last?["input"], ["app_id": "jd"], "tool_use replayed with parsed input")
}

suite("Anthropic server-side fallback boundary") {
    let acc = AnthropicAccumulator()
    _ = try feed(acc, [
        (nil, #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"x","signature":"s1"}}"#),
        (nil, #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":"partial"}}"#),
        (nil, #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_old","name":"read_data","input":{}}}"#),
        (nil, #"{"type":"content_block_start","index":3,"content_block":{"type":"fallback","model":"claude-opus-4-8"}}"#),
        (nil, #"{"type":"content_block_start","index":4,"content_block":{"type":"text","text":"continued"}}"#),
        (nil, #"{"type":"content_block_start","index":5,"content_block":{"type":"tool_use","id":"toolu_new","name":"read_data","input":{}}}"#),
        (nil, #"{"type":"content_block_delta","index":5,"delta":{"type":"input_json_delta","partial_json":"{\"keys\":[\"a\"]}"}}"#),
        (nil, #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#),
    ])
    let result = try acc.finish()
    let types = (result.replay?.payload.arrayValue ?? []).compactMap { $0["type"]?.stringValue }
    expectEqual(types, ["text", "fallback", "text", "tool_use"], "only text survives before the fallback block, which stays in place")
    expectEqual(result.toolCalls.map(\.id), ["toolu_new"], "the declined attempt's tool call is not run")
}

suite("Anthropic refusal, truncation and errors") {
    let refused = AnthropicAccumulator()
    _ = try feed(refused, [
        (nil, #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"x","input":{}}}"#),
        (nil, #"{"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber","explanation":"no"}}}"#),
    ])
    let refusal = try refused.finish()
    expectEqual(refusal.stopReason, .refusal("no"), "refusal surfaced")
    check(refusal.toolCalls.isEmpty, "no tool calls run on a refusal")

    let truncated = AnthropicAccumulator()
    _ = try feed(truncated, [
        (nil, #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"long"}}"#),
        (nil, #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t","name":"x","input":{}}}"#),
        (nil, #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"a\":"}}"#),
        (nil, #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#),
    ])
    let cut = try truncated.finish()
    expectEqual(cut.stopReason, .maxTokens, "max_tokens surfaced")
    check(cut.toolCalls.isEmpty && cut.replay?.payload.arrayValue?.count == 1, "half-written tool call dropped")

    do {
        _ = try AnthropicAccumulator().consume(event: "error", data: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        check(false, "error event throws")
    } catch {
        expectEqual((error as? LLMError)?.errorDescription, "Overloaded（overloaded_error）", "error message extracted")
    }
    do {
        _ = try AnthropicAccumulator().finish()
        check(false, "empty turn throws")
    } catch {
        expectEqual(error as? LLMError, .emptyResponse, "empty turn is an error")
    }
}

suite("Anthropic history replay") {
    var reply = AssistantMessage(role: .assistant)
    reply.blocks = [AssistantBlock(id: "b0", kind: .text, text: "查一下"), AssistantBlock(id: "b1", kind: .toolCall, text: "toolu_1")]
    reply.toolCalls = [AssistantToolCall(id: "toolu_1", name: "get_app", arguments: #"{"app_id":"jd"}"#, status: .succeeded, output: "{}")]
    reply.replay = AssistantReplay(style: .anthropic, payload: [
        ["type": "thinking", "thinking": "", "signature": "sig"],
        ["type": "text", "text": "查一下"],
        ["type": "tool_use", "id": "toolu_1", "name": "get_app", "input": ["app_id": "jd"]],
    ])
    let messages = AnthropicFormat.messages([.user("看看京东"), reply, .user("继续")])
    expectEqual(messages.count, 3, "user / assistant / user (results merged with the next question)")
    expectEqual(messages[1]["content"]?.arrayValue?.first?["type"], .string("thinking"), "thinking replayed verbatim")
    let last = messages[2]["content"]?.arrayValue ?? []
    expectEqual(last.first?["type"], .string("tool_result"), "tool_result first")
    expectEqual(last.first?["tool_use_id"], .string("toolu_1"), "result paired by id")
    expectEqual(last.last?["text"], .string("继续"), "next question in the same user turn")

    // Produced by another protocol: rebuilt, thinking dropped, unfinished calls skipped.
    var foreign = reply
    foreign.replay = AssistantReplay(style: .openAIChat, payload: ["reasoning_content": "r"])
    foreign.blocks.insert(AssistantBlock(id: "t", kind: .thinking, text: "hmm"), at: 0)
    foreign.blocks.append(AssistantBlock(id: "b9", kind: .toolCall, text: "pending"))
    foreign.toolCalls.append(AssistantToolCall(id: "pending", name: "x", arguments: "{"))
    let rebuilt = AnthropicFormat.messages([.user("q"), foreign])
    let content = rebuilt[1]["content"]?.arrayValue ?? []
    expectEqual(content.compactMap { $0["type"]?.stringValue }, ["text", "tool_use"], "rebuilt without thinking or unfinished calls")
    expectEqual(rebuilt[2]["content"]?.arrayValue?.count, 1, "one result for the one finished call")

    var denied = reply
    denied.toolCalls[0].status = .denied
    denied.toolCalls[0].output = nil
    let deniedResult = AnthropicFormat.messages([.user("q"), denied])[2]["content"]?.arrayValue?.first
    expectEqual(deniedResult?["is_error"], .bool(true), "denied call is an error result")
    expectEqual(deniedResult?["content"], .string("用户拒绝执行此操作。"), "denied call explains itself")
}

// MARK: - OpenAI Chat Completions

suite("OpenAI Chat stream") {
    let acc = OpenAIChatAccumulator()
    let events = try feed(acc, [
        (nil, #"{"model":"deepseek-chat","choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"想想"}}]}"#),
        (nil, #"{"choices":[{"index":0,"delta":{"content":"好的"}}]}"#),
        (nil, #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read_data","arguments":""}}]}}]}"#),
        (nil, #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"keys\":"}}]}}]}"#),
        (nil, #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"[\"a\"]}"}}]}}]}"#),
        (nil, #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_2","function":{"name":"get_environment","arguments":"{}"}}]}}]}"#),
        (nil, #"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#),
    ])
    expectEqual(texts(events), "好的", "content streamed")
    let result = try acc.finish()
    expectEqual(result.stopReason, .toolUse, "tool_calls finish")
    expectEqual(result.blocks.map(\.kind), [.thinking, .text, .toolCall, .toolCall], "block order")
    expectEqual(result.toolCalls.map(\.arguments), [#"{"keys":["a"]}"#, "{}"], "fragmented arguments joined")
    expectEqual(result.replay?.payload["reasoning_content"], .string("想想"), "reasoning kept for replay")

    let stopped = OpenAIChatAccumulator()
    _ = try feed(stopped, [(nil, #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c","function":{"name":"get_environment","arguments":"{}"}}]},"finish_reason":"stop"}]}"#)])
    expectEqual(try stopped.finish().stopReason, .toolUse, "tool calls ending with \"stop\" still run")

    do {
        _ = try OpenAIChatAccumulator().consume(event: nil, data: #"{"error":{"message":"bad key","type":"invalid_request_error"}}"#)
        check(false, "error chunk throws")
    } catch {
        check((error as? LLMError)?.errorDescription?.contains("bad key") == true, "error chunk message")
    }
    let complete = OpenAIChatAccumulator()
    _ = try complete.consumeComplete(json(#"{"choices":[{"message":{"content":"done"},"finish_reason":"stop"}]}"#))
    expectEqual(try complete.finish().blocks.first?.text, "done", "non-streaming body parsed")
}

suite("OpenAI Chat history and body") {
    var reply = AssistantMessage(role: .assistant)
    reply.blocks = [AssistantBlock(id: "b0", kind: .toolCall, text: "call_1")]
    reply.toolCalls = [AssistantToolCall(id: "call_1", name: "read_data", arguments: "", status: .succeeded, output: "ok")]
    reply.replay = AssistantReplay(style: .openAIChat, payload: ["reasoning_content": "r"])
    let messages = OpenAIChatFormat.messages([.user("q"), reply], system: "sys")
    expectEqual(messages.map { $0["role"]?.stringValue ?? "" }, ["system", "user", "assistant", "tool"], "roles")
    expectEqual(messages[2]["content"], .null, "content null beside tool calls")
    expectEqual(messages[2]["tool_calls"]?.arrayValue?.first?["function"]?["arguments"], .string("{}"), "empty arguments sent as {}")
    expectEqual(messages[2]["reasoning_content"], .string("r"), "reasoning_content echoed")
    expectEqual(messages[3]["tool_call_id"], .string("call_1"), "tool result paired")

    let body = OpenAIChatFormat.body(for: LLMRequest(endpoint: endpoint(.openAIChat), system: "", messages: [.user("q")],
                                                     tools: [LLMToolSpec(name: "t", description: "d", parameters: ["type": "object"])]))
    check(body["max_tokens"] == nil, "max_tokens left to the server")
    expectEqual(body["tools"]?.arrayValue?.first?["function"]?["name"], .string("t"), "function tool shape")
}

// MARK: - OpenAI Responses

suite("OpenAI Responses stream and replay") {
    let acc = OpenAIResponsesAccumulator()
    let events = try feed(acc, [
        ("response.created", #"{"type":"response.created","response":{"id":"resp_1","model":"gpt-x","output":[]}}"#),
        (nil, #"{"type":"response.output_item.added","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[]}}"#),
        (nil, #"{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","delta":"Plan"}"#),
        (nil, #"{"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[{"type":"summary_text","text":"Plan"}]}}"#),
        (nil, #"{"type":"response.output_item.added","output_index":1,"item":{"type":"message","id":"msg_1","role":"assistant","content":[]}}"#),
        (nil, #"{"type":"response.output_text.delta","item_id":"msg_1","delta":"Hi"}"#),
        (nil, #"{"type":"response.output_item.done","output_index":1,"item":{"type":"message","id":"msg_1","role":"assistant","content":[{"type":"output_text","text":"Hi"}]}}"#),
        (nil, #"{"type":"response.output_item.added","output_index":2,"item":{"type":"function_call","id":"fc_1","call_id":"call_9","name":"get_app","arguments":""}}"#),
        (nil, #"{"type":"response.function_call_arguments.delta","item_id":"fc_1","delta":"{\"app_id\":\"x\"}"}"#),
        (nil, #"{"type":"response.output_item.done","output_index":2,"item":{"type":"function_call","id":"fc_1","call_id":"call_9","name":"get_app","arguments":"{\"app_id\":\"x\"}"}}"#),
        (nil, #"{"type":"response.completed","response":{"status":"completed","model":"gpt-x"}}"#),
    ])
    expectEqual(texts(events), "Hi", "text streamed")
    check(events.contains { if case .toolCallArgumentsDelta("call_9", _) = $0 { return true }; return false }, "argument deltas keyed by call_id")
    let result = try acc.finish()
    expectEqual(result.stopReason, .toolUse, "function call stops for tools")
    expectEqual(result.blocks.map(\.kind), [.thinking, .text, .toolCall], "block order follows output items")
    expectEqual(result.toolCalls.first?.id, "call_9", "call_id used as the call id")
    expectEqual(result.replay?.payload.arrayValue?.count, 3, "all output items kept for replay")

    var reply = AssistantMessage(role: .assistant, blocks: result.blocks, toolCalls: result.toolCalls, replay: result.replay)
    reply.toolCalls[0].status = .succeeded
    reply.toolCalls[0].output = "{}"
    let input = OpenAIResponsesFormat.input([.user("q"), reply])
    expectEqual(input.compactMap { $0["type"]?.stringValue ?? $0["role"]?.stringValue },
                ["user", "reasoning", "message", "function_call", "function_call_output"], "items replayed, output appended")
    expectEqual(input.last?["call_id"], .string("call_9"), "output paired by call_id")

    let body = OpenAIResponsesFormat.body(for: LLMRequest(endpoint: endpoint(.openAIResponses), system: "sys", messages: [.user("q")],
                                                          tools: [LLMToolSpec(name: "t", description: "d", parameters: ["type": "object"])]))
    expectEqual(body["instructions"], .string("sys"), "system as instructions")
    expectEqual(body["tools"]?.arrayValue?.first?["strict"], .bool(false), "tools not strict (optional properties)")

    do {
        _ = try OpenAIResponsesAccumulator().consume(event: nil, data: #"{"type":"response.failed","response":{"status":"failed","error":{"code":"server_error","message":"boom"}}}"#)
        check(false, "failed response throws")
    } catch {
        check((error as? LLMError)?.errorDescription?.contains("boom") == true, "failure message")
    }
}

// MARK: - Errors and transcript

suite("Error bodies and transcript helpers") {
    expectEqual(LLMErrorText.message(from: Data(#"{"error":{"message":"Incorrect API key","code":"invalid_api_key"}}"#.utf8)),
                "Incorrect API key（invalid_api_key）", "OpenAI error body")
    expectEqual(LLMErrorText.message(from: Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)),
                "invalid x-api-key（authentication_error）", "Anthropic error body")
    expectEqual(LLMErrorText.message(from: Data("<html>".utf8)), "服务返回了网页而不是 API 响应，请检查 API 地址", "HTML body explained")

    var conversation = AssistantConversation()
    for index in 0..<5 {
        conversation.messages.append(.user("q\(index)"))
        conversation.messages.append(AssistantMessage(role: .assistant, blocks: [AssistantBlock(id: "b0", kind: .text, text: "a")]))
    }
    let recent = conversation.recentMessages(turns: 2)
    expectEqual(recent.count, 4, "last two turns")
    expectEqual(recent.first?.text, "q3", "cut at a user message")
    expectEqual(conversation.recentMessages(turns: 10).count, 10, "short history kept whole")

    let encoded = try JSONEncoder().encode(conversation)
    let decoded = try JSONDecoder().decode(AssistantConversation.self, from: encoded)
    expectEqual(decoded, conversation, "conversation round-trips through JSON")
}

// MARK: - Attachments and files

func attachment(_ name: String, _ kind: AssistantFile.Kind, mime: String = "text/plain") -> AssistantFile {
    AssistantFile(name: name, kind: kind, mimeType: mime, byteCount: 10)
}

suite("Attachments in user messages") {
    let json = attachment("backup.json", .text, mime: "application/json")
    let photo = attachment("IMG_1.jpg", .image, mime: "image/jpeg")
    let gone = attachment("old.pdf", .pdf, mime: "application/pdf")
    let message = AssistantMessage.user("看看这个", attachments: [json, photo, gone])
    let contents: [UUID: LLMAttachmentContent] = [
        json.id: .text(#"{"a":1}"#),
        photo.id: .image(mediaType: "image/jpeg", base64: "QUJD"),
    ]
    let content = LLMAttachments.userContent(message, attachments: contents)
    expectEqual(content.images, [LLMUserContent.Image(mediaType: "image/jpeg", base64: "QUJD")], "image passed through")
    expectEqual(content.text, """
    <attachment name="backup.json" kind="text" chars="7">
    {"a":1}
    </attachment>

    <attachment name="IMG_1.jpg" kind="image"/>

    <attachment name="old.pdf" kind="pdf" missing="true"/>（这个附件的文件已不存在。）

    看看这个
    """, "attachments described in order, then the question")

    let long = String(repeating: "x", count: LLMAttachments.inlineCharacterLimit + 5)
    let big = attachment("big.log", .text)
    let truncated = LLMAttachments.userContent(.user("", attachments: [big]), attachments: [big.id: .text(long)]).text
    check(truncated.contains(#"chars="30005" truncated="true""#), "truncation marked")
    check(truncated.contains("read_attachment"), "the model is told how to read the rest")
    check(!truncated.contains(String(repeating: "x", count: LLMAttachments.inlineCharacterLimit + 1)), "only the limit is inlined")

    let quoted = LLMAttachments.describe(attachment("a\"b\nc.txt", .text), content: .text("t"))
    check(quoted.hasPrefix(#"<attachment name="a'b c.txt""#), "names cannot break the tag")

    // Wire formats
    let chat = OpenAIChatFormat.messages([message], system: "", attachments: contents)
    let parts = chat.first?["content"]?.arrayValue ?? []
    expectEqual(parts.compactMap { $0["type"]?.stringValue }, ["text", "image_url"], "chat: text then image parts")
    expectEqual(parts.last?["image_url"]?["url"], .string("data:image/jpeg;base64,QUJD"), "chat: data URL")
    let textOnly = OpenAIChatFormat.messages([.user("q", attachments: [json])], system: "", attachments: contents)
    check(textOnly.first?["content"]?.stringValue?.hasPrefix("<attachment name=\"backup.json\"") == true,
          "chat: text attachments keep the plain string form")

    let responses = OpenAIResponsesFormat.input([message], attachments: contents)
    let items = responses.first?["content"]?.arrayValue ?? []
    expectEqual(items.compactMap { $0["type"]?.stringValue }, ["input_text", "input_image"], "responses: input parts")
    expectEqual(items.last?["image_url"], .string("data:image/jpeg;base64,QUJD"), "responses: data URL")

    let anthropic = AnthropicFormat.messages([message], attachments: contents)
    let blocks = anthropic.first?["content"]?.arrayValue ?? []
    expectEqual(blocks.compactMap { $0["type"]?.stringValue }, ["image", "text"], "anthropic: image first")
    expectEqual(blocks.first?["source"], ["type": "base64", "media_type": "image/jpeg", "data": "QUJD"], "anthropic: base64 source")

    let onlyImage = AnthropicFormat.messages([.user("", attachments: [photo])], attachments: contents)
    expectEqual(onlyImage.first?["content"]?.arrayValue?.count, 2, "an image without a question still has its tag")
}

suite("File store") {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("relay-files-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = AssistantFileStore(root: root)
    let conversation = UUID()

    let text = try store.save(Data("const a = 1".utf8), name: "../a/b.js", kind: .text, mimeType: "text/javascript", in: conversation)
    expectEqual(text.name, "_a_b.js", "path characters and leading dots removed")
    expectEqual(text.textLength, 11, "text length recorded")
    expectEqual(store.url(for: text, in: conversation).lastPathComponent, "_a_b.js", "stored under its own name")
    expectEqual(store.content(of: text, in: conversation), .text("const a = 1"), "text content")

    let pdf = try store.save(Data("%PDF".utf8), name: "doc.pdf", kind: .pdf, mimeType: "application/pdf",
                             extractedText: "第一页", in: conversation)
    expectEqual(store.text(of: pdf, in: conversation), "第一页", "PDF reads its extracted text")
    expectEqual(pdf.textLength, 3, "PDF text length")

    let image = try store.save(Data([0xFF, 0xD8, 0xFF]), name: "p.jpg", kind: .image, mimeType: "image/jpeg", in: conversation)
    expectEqual(store.content(of: image, in: conversation), .image(mediaType: "image/jpeg", base64: "/9j/"), "image as base64")
    check(store.text(of: image, in: conversation) == nil, "images have no text")

    store.remove(text, in: conversation)
    check(store.content(of: text, in: conversation) == nil, "removed file has no content")
    check(store.content(of: pdf, in: conversation) != nil, "other files stay")
    store.removeAll(in: conversation)
    check(!FileManager.default.fileExists(atPath: store.folder(for: conversation).path), "conversation folder removed")

    do {
        _ = try store.save(Data(count: AssistantFileStore.maxBytes + 1), name: "huge.txt", kind: .text, mimeType: "text/plain", in: conversation)
        check(false, "oversized file refused")
    } catch {
        check(error is AssistantFileStore.StoreError, "size limit error")
    }
}

suite("Conversation deletion prevents late file saves") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-file-delete-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = AssistantFileStore(root: dir)
    let exportStore = store
    let deletedID = UUID()
    let otherID = UUID()
    let data = Data("export contents".utf8)
    _ = try store.save(data, name: "original.txt", kind: .text, mimeType: "text/plain", in: deletedID)
    let unrelated = try store.save(data, name: "unrelated.txt", kind: .text, mimeType: "text/plain", in: otherID)
    store.removeAll(in: deletedID)

    do {
        _ = try exportStore.save(data, name: "late.txt", kind: .text, mimeType: "text/plain", in: deletedID)
        check(false, "an export using the shared store cannot save into a deleted conversation")
    } catch AssistantFileStore.StoreError.conversationDeleted {
        check(true, "an export using the shared store cannot save into a deleted conversation")
    }
    check(!FileManager.default.fileExists(atPath: store.folder(for: deletedID).path), "late export leaves no files behind")
    expectEqual(store.text(of: unrelated, in: otherID), "export contents", "other conversation's files remain readable")
    let newFile = try exportStore.save(data, name: "new.txt", kind: .text, mimeType: "text/plain", in: otherID)
    expectEqual(store.text(of: newFile, in: otherID), "export contents", "other conversations can still save files")
}

suite("Text decoding and names") {
    expectEqual(AssistantFileStore.decodeText(Data([0xEF, 0xBB, 0xBF] + Array("{}".utf8))), "{}", "UTF-8 BOM stripped")
    expectEqual(AssistantFileStore.decodeText(Data("中文".utf8)), "中文", "UTF-8")
    expectEqual(AssistantFileStore.decodeText(Data([0xFF, 0xFE, 0x2D, 0x4E])), "中", "UTF-16 LE with BOM")
    expectEqual(AssistantFileStore.decodeText(Data([0xD6, 0xD0, 0xCE, 0xC4])), "中文", "GBK text")
    check(AssistantFileStore.decodeText(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])) == nil, "binary refused")
    expectEqual(AssistantFileStore.decodeText(Data()), "", "empty file is empty text")

    expectEqual(AssistantFileStore.sanitizedName("  "), "file", "empty name")
    let long = AssistantFileStore.sanitizedName(String(repeating: "长", count: 150) + ".json")
    check(long.count == 100 && long.hasSuffix(".json"), "long names keep their extension")
    expectEqual(AssistantFileStore.mimeType(forTextFile: "x.JS"), "text/javascript", "MIME by extension")
}

suite("Transcript compatibility and export") {
    // Saved before attachments existed.
    let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","createdAt":0,"blocks":[{"id":"u0","kind":"text","text":"hi"}],"toolCalls":[]}"#
    let decoded = try JSONDecoder().decode(AssistantMessage.self, from: Data(old.utf8))
    check(decoded.attachments.isEmpty && decoded.text == "hi", "old messages decode without attachments")
    let oldCall = #"{"id":"c","name":"read_data","arguments":"{}","status":"succeeded"}"#
    let decodedCall = try JSONDecoder().decode(AssistantToolCall.self, from: Data(oldCall.utf8))
    check(decodedCall.file == nil, "old calls decode without a file")

    var conversation = AssistantConversation(title: "导出测试")
    conversation.messages.append(.user("导出数据", attachments: [attachment("a.json", .text)]))
    var reply = AssistantMessage(role: .assistant, blocks: [
        AssistantBlock(id: "b0", kind: .thinking, text: "secret"),
        AssistantBlock(id: "b1", kind: .text, text: "好的"),
        AssistantBlock(id: "b2", kind: .toolCall, text: "c1"),
    ], model: "m")
    reply.toolCalls = [AssistantToolCall(id: "c1", name: "export_file", arguments: "{}", status: .succeeded,
                                         file: attachment("out.json", .text))]
    conversation.messages.append(reply)
    let markdown = conversation.markdown(toolTitle: { $0 == "export_file" ? "导出文件" : $0 })
    check(markdown.hasPrefix("# 导出测试"), "title")
    check(markdown.contains("附件：`a.json`"), "attachments listed")
    check(markdown.contains("> 🔧 导出文件 · 完成 · 文件 `out.json`"), "tool calls summarized")
    check(!markdown.contains("secret"), "thinking left out")
    check(markdown.contains("## 助手 · m"), "model named")

    let encoded = try JSONEncoder().encode(conversation)
    let roundTrip = try JSONDecoder().decode(AssistantConversation.self, from: encoded)
    expectEqual(roundTrip, conversation, "files survive a round trip")
}

// MARK: - Markdown

suite("Markdown blocks") {
    let doc = MarkdownParser.parse("""
    # 标题 #
    第一段
    第二行

    ```javascript
    const $ = new Env('x')
    $.done()
    ```

    > 引用
    继续

    ---
    """)
    expectEqual(doc, [
        .heading(level: 1, text: "标题"),
        .paragraph("第一段\n第二行"),
        .code(language: "javascript", code: "const $ = new Env('x')\n$.done()", closed: true),
        .quote([.paragraph("引用\n继续")]),
        .rule,
    ], "headings, paragraphs, fences, quotes, rules")

    expectEqual(MarkdownParser.parse("说明：\n```json\n{\"a\": 1"), [
        .paragraph("说明："),
        .code(language: "json", code: "{\"a\": 1", closed: false),
    ], "an unclosed fence is a code block still streaming")

    expectEqual(MarkdownParser.parse("````md\n```js\nx\n```\n````"), [
        .code(language: "md", code: "```js\nx\n```", closed: true),
    ], "longer fence contains shorter ones")
}

suite("Markdown lists") {
    let nested = MarkdownParser.parse("""
    步骤：
    1. 打开 **BoxJS**
       - 进入设置
       - 点击 `保存`
    2. 运行脚本

    3. 完成
    后续段落不缩进
    """)
    guard case .paragraph("步骤：") = nested.first, case .list(let list)? = nested.dropFirst().first else {
        check(false, "paragraph followed directly by a list: \(nested)")
        return
    }
    check(list.ordered && list.start == 1, "ordered from 1")
    expectEqual(list.items.count, 3, "blank line inside keeps one list")
    expectEqual(list.items[0].blocks, [
        .paragraph("打开 **BoxJS**"),
        .list(MarkdownList(ordered: false, start: 1, items: [
            MarkdownListItem(task: nil, blocks: [.paragraph("进入设置")]),
            MarkdownListItem(task: nil, blocks: [.paragraph("点击 `保存`")]),
        ])),
    ], "nested bullets belong to the first item")
    expectEqual(list.items[2].blocks, [.paragraph("完成\n后续段落不缩进")], "lazy continuation stays in the item")

    let tasks = MarkdownParser.parse("- [x] 已备份\n- [ ] 修改设置\n* 其他")
    guard case .list(let taskList)? = tasks.first else { check(false, "task list parsed"); return }
    expectEqual(taskList.items.map(\.task), [true, false, nil], "task boxes")

    let loose = MarkdownParser.parse("1. a\n  - under-indented child\n2. b")
    guard case .list(let looseList)? = loose.first else { check(false, "list parsed"); return }
    expectEqual(looseList.items.count, 2, "under-indented child does not split the list")

    expectEqual(MarkdownParser.parse("- - -"), [.rule], "spaced dashes are a rule, not a list")
    expectEqual(MarkdownParser.parse("-1 是负数"), [.paragraph("-1 是负数")], "a dash without a space is text")
}

suite("Markdown tables") {
    let doc = MarkdownParser.parse("""
    | 键 | 值 | 说明 |
    |:---|---:|:---:|
    | `a|b` | 1 | x \\| y |
    | c | 2 |
    不是表格的段落
    """)
    guard case .table(let table)? = doc.first else { check(false, "table parsed: \(doc)"); return }
    expectEqual(table.header, ["键", "值", "说明"], "header cells")
    expectEqual(table.alignments, [.leading, .trailing, .center], "alignments")
    expectEqual(table.rows, [["`a|b`", "1", "x | y"], ["c", "2", ""]], "pipes in code and escaped pipes; short rows padded")
    expectEqual(doc.count, 2, "table ends at a line without pipes")

    expectEqual(MarkdownParser.parse("a | b\n---"), [.paragraph("a | b"), .rule], "mismatched delimiter is not a table")
}

// MARK: - Background tasks, persistence recovery, and stream buffering

func runMainActorAsync(_ timeout: TimeInterval = 5, _ body: @escaping @MainActor () async throws -> Void) throws {
    var done = false
    var thrown: Error?
    Task { @MainActor in
        do { try await body() } catch { thrown = error }
        done = true
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !done && Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
    }
    check(done, "async block completed before timeout")
    if let thrown { throw thrown }
}

@MainActor
func waitUntil(_ timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

@MainActor
final class FakeBackgroundTasks: AssistantBackgroundTasks {
    private(set) var begun: [String] = []
    private(set) var ended: [AssistantBackgroundLease] = []
    private(set) var completionResults: [AssistantBackgroundLease: Bool] = [:]
    private(set) var progressReports: [AssistantBackgroundLease] = []
    private(set) var held: [AssistantBackgroundLease: String] = [:]
    private(set) var strayEnds = 0
    var grants = true
    private(set) var continuedTitles: [String] = []
    var fallback: (@MainActor () -> Void)?
    var onEnd: (AssistantBackgroundLease) -> Void = { _ in }
    private var handlers: [AssistantBackgroundLease: @MainActor (AssistantBackgroundLease) -> Void] = [:]
    private var next = 1

    func begin(_ work: AssistantBackgroundWork, expired: @escaping @MainActor (AssistantBackgroundLease) -> Void) -> AssistantBackgroundLease? {
        let name = work.name
        if case .continuedTurn(let title) = work { continuedTitles.append(title) }
        begun.append(name)
        guard grants else { return nil }
        let lease = AssistantBackgroundLease(id: next)
        next += 1
        held[lease] = name
        handlers[lease] = expired
        return lease
    }

    func end(_ lease: AssistantBackgroundLease) {
        guard held.removeValue(forKey: lease) != nil else {
            strayEnds += 1
            return
        }
        handlers[lease] = nil
        ended.append(lease)
        onEnd(lease)
    }

    func end(_ lease: AssistantBackgroundLease, success: Bool) {
        completionResults[lease] = success
        end(lease)
    }

    func reportProgress(for lease: AssistantBackgroundLease) {
        progressReports.append(lease)
    }

    func showFallback(for lease: AssistantBackgroundLease, _ show: @escaping @MainActor () -> Void) {
        fallback = show
    }

    func lease(named name: String) -> AssistantBackgroundLease? {
        held.first { $0.value == name }?.key
    }

    func expire(_ lease: AssistantBackgroundLease) -> Bool {
        guard let handler = handlers[lease] else { return true }
        handler(lease)
        return held[lease] == nil
    }
}

final class MockStreamURLProtocol: URLProtocol {
    struct Stub {
        var status: Int = 200
        var headers: [String: String] = ["Content-Type": "text/event-stream"]
        var chunks: [Data]
        var holdOpen = false
        var errorAfterChunks: Error?
        var expectedResource: (method: String, path: String)?
    }

    static var nextStub: Stub?
    private let lock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let stub = Self.nextStub else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        Self.nextStub = nil
        if let resource = stub.expectedResource,
           request.httpMethod != resource.method || request.url?.path != resource.path {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let runLoop = CFRunLoopGetCurrent()
        let mode = CFRunLoopCopyCurrentMode(runLoop).map { $0.rawValue as String } ?? CFRunLoopMode.defaultMode.rawValue as String
        let modes = [mode, CFRunLoopMode.commonModes.rawValue as String] as CFArray
        func onLoaderThread(_ block: @escaping () -> Void) {
            CFRunLoopPerformBlock(runLoop, modes, block)
            CFRunLoopWakeUp(runLoop)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        DispatchQueue(label: "assistant.mock.protocol").async { [self] in
            onLoaderThread { [self] in
                guard !isStopped else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            for chunk in stub.chunks {
                onLoaderThread { [self] in
                    guard !isStopped else { return }
                    client?.urlProtocol(self, didLoad: chunk)
                }
            }
            if stub.holdOpen { return }
            if stub.errorAfterChunks != nil {
                Thread.sleep(forTimeInterval: 0.05)
            }
            onLoaderThread { [self] in
                guard !isStopped else { return }
                if let error = stub.errorAfterChunks {
                    client?.urlProtocol(self, didFailWithError: error)
                } else {
                    client?.urlProtocolDidFinishLoading(self)
                }
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    override func stopLoading() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}

suite("Interrupted conversation recovery") {
    var conv = AssistantConversation(title: "中断恢复")
    conv.messages.append(.user("帮我检查"))
    var reply = AssistantMessage(
        role: .assistant,
        blocks: [
            AssistantBlock(id: "b0", kind: .text, text: "已读取一部分"),
            AssistantBlock(id: "b1", kind: .toolCall, text: "c_ok"),
            AssistantBlock(id: "b2", kind: .toolCall, text: "c_run"),
            AssistantBlock(id: "b3", kind: .toolCall, text: "c_wait"),
            AssistantBlock(id: "b4", kind: .toolCall, text: "c_partial"),
        ],
        toolCalls: [
            AssistantToolCall(id: "c_ok", name: "get_environment", arguments: "{}", status: .succeeded, output: "{}"),
            AssistantToolCall(id: "c_run", name: "save_data", arguments: #"{"items":[{"key":"a","value":"b"}]}"#, status: .running),
            AssistantToolCall(id: "c_wait", name: "run_app_script", arguments: #"{"app_id":"a"}"#, status: .awaitingApproval),
            AssistantToolCall(id: "c_partial", name: "get_app", arguments: #"{"app_id":"incomp"#, status: .pending),
        ],
        replay: AssistantReplay(style: .openAIChat, payload: ["reasoning_content": "thinking"]),
        isInProgress: true
    )
    conv.messages.append(reply)

    let recovered = conv.recoveringInterrupted()
    check(recovered.changed, "in-progress message detected as needing recovery")
    let msg = recovered.conversation.messages[1]
    check(msg.isInProgress == nil, "isInProgress cleared")
    check(msg.replay == nil, "replay cleared")
    expectEqual(msg.note, "已中断", "interrupted note set")
    check(msg.isStoppedOrInterrupted && !msg.isRetryable, "an unknown tool outcome blocks retry after recovery")
    expectEqual(msg.toolCalls.map(\.id), ["c_ok", "c_run", "c_wait"], "incomplete streaming call dropped")
    expectEqual(msg.toolCalls.map(\.status), [.succeeded, .outcomeUnknown, .cancelled], "recovery distinguishes dispatched and waiting calls")
    expectEqual(msg.toolCall(id: "c_ok")?.output, "{}", "confirmed result preserved")
    check(msg.toolCall(id: "c_run")?.outputForModel.contains("请先核实实际状态") == true,
          "uncertain outcome asks the model to check actual state before retrying")
    expectEqual(msg.toolCall(id: "c_wait")?.output, "操作未执行：任务已中断。", "waiting call did not run")
    check(!msg.blocks.contains { $0.kind == .toolCall && $0.text == "c_partial" }, "dropped call block removed")
    check(recovered.conversation.markdown().contains("save_data · 结果待核实"), "Markdown shows the unknown outcome")

    let encoded = try JSONEncoder().encode(msg)
    var reloaded = try JSONDecoder().decode(AssistantMessage.self, from: encoded)
    expectEqual(reloaded, msg, "unknown outcomes survive encoding and decoding")
    reloaded.error = "连接中断"
    check(!reloaded.isRetryable, "a network error cannot make an unknown outcome retryable")

    let secondPass = recovered.conversation.recoveringInterrupted()
    check(!secondPass.changed, "recovery is idempotent")

    reply.isInProgress = nil
    reply.toolCalls = []
    reply.blocks = [AssistantBlock(id: "b0", kind: .text, text: "ok")]
    reply.note = "回复达到输出长度上限，已截断"
    check(!reply.isRetryable && !reply.isStoppedOrInterrupted, "maxTokens note is not marked stopped/interrupted")
}

suite("Interrupted tool results preserve safe retries") {
    let succeeded = AssistantToolCall(id: "confirmed", name: "save_data", arguments: "{}", status: .succeeded, output: "completed")
    var stopped = AssistantMessage(role: .assistant, toolCalls: [
        succeeded,
        AssistantToolCall(id: "queued", name: "save_data", arguments: "{}"),
        AssistantToolCall(id: "waiting", name: "save_data", arguments: "{}", status: .awaitingApproval),
    ], note: "已停止")
    for index in stopped.toolCalls.indices {
        stopped.toolCalls[index].markInterrupted(cancelledOutput: "未执行")
    }
    expectEqual(stopped.toolCalls.first, succeeded, "interrupting a batch preserves a confirmed result")
    expectEqual(stopped.toolCalls.dropFirst().map(\.status), [.cancelled, .cancelled], "pre-dispatch calls are cancelled")
    expectEqual(stopped.toolCalls.dropFirst().map(\.outputForModel), ["未执行", "未执行"], "cancelled calls report that they did not run")
    check(stopped.isRetryable, "a confirmed result and calls that never ran do not block retry")
    stopped.error = "BoxJS 地址已更改，工具已停止。"
    check(stopped.hasSuccessfulTools && stopped.isRetryable, "a retry must keep the previous successful write")
}

suite("Only explicitly safe tools can run in the background") {
    for name in ["get_environment", "get_app", "read_data", "search_apps", "list_backups", "list_subscriptions", "read_attachment"] {
        check(AssistantToolCall(id: "read", name: name, arguments: "{}").allowsBackgroundExecution, name)
    }
    for name in ["save_data", "run_script_code", "refresh_subscriptions", "set_favorite", "create_backup",
                 "run_app_script", "apply_session", "add_subscription", "export_file", "fetch_url", "future_tool"] {
        check(!AssistantToolCall(id: "write", name: name, arguments: "{}").allowsBackgroundExecution, name)
    }
}

suite("Pending tool approvals survive relaunch without repeating successful calls") {
    let successful = AssistantToolCall(id: "one", name: "save_data", arguments: "{}", status: .succeeded, output: "ok")
    let waiting = AssistantToolCall(id: "two", name: "save_data", arguments: "{}", status: .awaitingApproval)
    var message = AssistantMessage(role: .assistant, toolCalls: [successful, waiting], isInProgress: true)
    message.pendingTools = .init(turnID: UUID(), endpointFingerprint: "api", boxURLFingerprint: "box",
                                 usesRemoteResponses: false)
    var conversation = AssistantConversation(messages: [.user("write"), message])
    let decoded = try JSONDecoder().decode(AssistantConversation.self, from: JSONEncoder().encode(conversation))
    let restored = decoded.recoveringInterrupted().conversation.messages.last
    expectEqual(restored, message, "cold start keeps the pending batch and all earlier results")
    expectEqual(restored?.toolCalls.filter { !$0.status.isFinished }.map(\.id), ["two"], "resume only pending tools")
    conversation.messages[1].toolCalls[1].status = .running
    let interrupted = conversation.recoveringInterrupted().conversation.messages[1]
    check(!interrupted.hasContinuation && !interrupted.isRetryable, "never auto-resume a dispatched write")
    expectEqual(interrupted.toolCalls[1].status, .outcomeUnknown, "interrupted writes require verification")
}

suite("Conversation store flush, delete-wins, and recovery") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-conv-store-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = AssistantConversationStore(directory: dir)
    var conv = AssistantConversation(title: "测试对话")
    conv.messages.append(.user("在吗"))
    conv.messages.append(AssistantMessage(
        role: .assistant,
        blocks: [AssistantBlock(id: "b0", kind: .text, text: "已收到一半")],
        isInProgress: true
    ))
    store.save(conv)
    store.flushNow()

    let fileURL = dir.appendingPathComponent("\(conv.id.uuidString).json")
    check(FileManager.default.fileExists(atPath: fileURL.path), "flushNow writes snapshot to disk synchronously")

    // Cold reload in a new store instance recovers the interrupted conversation.
    let coldStore = AssistantConversationStore(directory: dir)
    let loaded = coldStore.loadAllWithRecovery()
    expectEqual(loaded.recoveredID, conv.id, "newest recovered conversation ID returned")
    expectEqual(loaded.conversations.first?.messages.last?.note, "已中断", "loaded reply marked interrupted")
    coldStore.flushNow()
    let reloaded = AssistantConversationStore(directory: dir).loadAllWithRecovery()
    check(reloaded.recoveredID == nil, "recovered file persisted without isInProgress")

    // Delete-wins: saving after delete never resurrects the file.
    coldStore.delete(conv.id)
    coldStore.save(conv)
    coldStore.flushNow()
    check(coldStore.isDeleted(conv.id), "store remembers deleted id")
    check(!FileManager.default.fileExists(atPath: fileURL.path), "deleted file stays deleted after subsequent save")
}

suite("Provider background responses survive cold launch") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-remote-response-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = AssistantConversationStore(directory: dir)
    let pending = AssistantPendingResponse(id: "resp_test", turnID: UUID(), endpointFingerprint: "endpoint",
                                           boxURLFingerprint: "box")
    var draft = AssistantMessage(role: .assistant, createdAt: Date(timeIntervalSince1970: 0),
                                 blocks: [AssistantBlock(id: "b0", kind: .text, text: "已收到一半")],
                                 isInProgress: true)
    draft.pendingResponse = pending
    let conversation = AssistantConversation(messages: [.user("长回复"), draft])
    store.save(conversation)
    store.flushNow()

    let loaded = AssistantConversationStore(directory: dir).loadAllWithRecovery()
    expectEqual(loaded.recoveredID, conversation.id, "relaunch reopens the pending conversation")
    expectEqual(loaded.conversations.first?.messages.last, draft, "relaunch retains the provider ID and partial reply")
    check(draft.isRetryable, "a provider snapshot can be reconnected")

    draft.isInProgress = nil
    draft.pendingResponse = nil
    draft.pendingCancellation = pending
    draft.note = "本机已停止，模型服务尚未确认取消。"
    let cancelled = try JSONDecoder().decode(AssistantMessage.self, from: JSONEncoder().encode(draft))
    check(cancelled.isRetryable && !cancelled.hasContinuation, "cancel retry cannot resume generation")
    expectEqual(cancelled.pendingCancellation, pending, "preserves the cancellation ID offline")
}

suite("Tool checkpoint reports disk write failures") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-checkpoint-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // A file at the destination prevents the store from writing a conversation.
    try Data().write(to: dir)
    let store = AssistantConversationStore(directory: dir)
    let conversation = AssistantConversation(title: "Checkpoint")

    try runMainActorAsync {
        store.save(conversation)
        let savedAtFilePath = await store.flushCheckpoint(for: conversation.id)
        check(!savedAtFilePath, "a flush does not report success after a failed write")

        try FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store.save(conversation)
        let savedAfterRetry = await store.flushCheckpoint(for: conversation.id)
        check(savedAfterRetry, "a successful save clears the previous error")

        store.delete(conversation.id)
        let savedAfterDeletion = await store.flushCheckpoint(for: conversation.id)
        check(!savedAfterDeletion, "a deleted conversation cannot confirm a checkpoint")
    }
}

suite("A chat gets one title before its first request") {
    var chat = AssistantConversation()
    expectEqual(chat.title, "新对话", "empty chat")
    let question = "你好！\n请帮我检查   BoxJS 订阅。再列出异常的项目。"
    chat.appendUserMessage(question)
    expectEqual(chat.title, "检查 BoxJS 订阅", "use the topic, skipping the greeting")
    expectEqual(chat.messages.first?.text, question, "the prompt is not edited")
    expectEqual(chat.activityTitle, chat.title, "same title on the lock screen")
    chat.appendUserMessage("继续", title: "另一个标题")
    expectEqual(chat.title, "检查 BoxJS 订阅", "follow-ups cannot rename a conversation")
    let saved = try JSONEncoder().encode(chat)
    let restored = try JSONDecoder().decode(AssistantConversation.self, from: saved)
    expectEqual(restored.activityTitle, chat.title, "restoration keeps the title")

    var fileChat = AssistantConversation()
    let file = AssistantFile(name: "脚本说明.pdf", kind: .pdf, mimeType: "application/pdf", byteCount: 10)
    fileChat.appendUserMessage("", attachments: [file])
    expectEqual(fileChat.title, file.name, "an attachment-only chat uses its file name")
    var explicit = AssistantConversation()
    explicit.appendUserMessage("脚本日志", title: "  测试应用 · 运行分析  ")
    expectEqual(explicit.title, "测试应用 · 运行分析", "keep a title supplied by the caller")
    var long = AssistantConversation()
    long.appendUserMessage(String(repeating: "🌦️", count: 32))
    expectEqual(long.title, String(repeating: "🌦️", count: 30) + "…", "truncate by character")
    for title in ["API key: secret", "token=12345", "Bearer abc.def", "密码：secret", "https://example.org/?a=b"] {
        expectEqual(AssistantConversation(title: title).activityTitle, "私密对话", "skip sensitive lock-screen titles")
    }
}

suite("Live Activity progress follows model and tool transitions") {
    var progress = AssistantActivityProgress()
    progress.beginStep(1)
    expectEqual(progress.update(.connecting, now: 0)?.title, "正在连接模型", "a connection is not yet output")
    expectEqual(progress.update(.thinking, now: 0.1)?.title, "正在思考", "thinking without exposing content")
    check(progress.update(.thinking, now: 2) == nil, "thinking deltas don't spam ActivityKit")
    expectEqual(progress.update(.generating, newCharacters: 3, now: 2)?.characters, 3, "first reply chunk")
    check(progress.update(.generating, newCharacters: 4, now: 4) == nil, "rate limit character updates")
    expectEqual(progress.update(.generating, newCharacters: 2, now: 5)?.characters, 9, "count coalesced text")
    let preparing = progress.update(.preparingTool, toolTitle: "搜索应用", toolIcon: "magnifyingglass", now: 5.1)
    expectEqual(preparing?.symbol, "magnifyingglass", "tool icon")
    expectEqual(preparing?.title, "准备搜索应用", "tool preparation is distinct from dispatch")
    expectEqual(progress.update(.runningTool, toolTitle: "搜索应用", now: 5.2)?.title, "正在搜索应用", "dispatch")
    expectEqual(progress.update(.runningTool, toolTitle: "读取数据", now: 5.3)?.title, "正在读取数据", "consecutive tools")
    expectEqual(progress.update(.waiting, toolTitle: "修改设置", now: 5.4)?.isRunning, false, "stop timer during waits")
    expectEqual(progress.update(.approval, toolTitle: "修改设置", now: 6)?.title, "等待确认 · 修改设置", "approval")
    progress.beginStep(2)
    expectEqual(progress.update(.analyzing, now: 6.1)?.step, 2, "subsequent model round")
    expectEqual(progress.update(.generating, newCharacters: 1, now: 6.2)?.characters, 1, "count resets each round")
    for phase in ["ready", "stopped", "failed", "completed", "generating", "waiting"] {
        let payload = Data(#"{"phase":"\#(phase)"}"#.utf8)
        let state = try JSONDecoder().decode(AssistantActivityStatus.self, from: payload)
        expectEqual(state.phase.rawValue, phase, "phase-only notifications and old activities are still decodable")
    }
}

suite("Background presentation and execution") {
    try runMainActorAsync {
        let tasks = FakeBackgroundTasks()
        let keeper = AssistantLeaseKeeper(background: tasks, flushAsync: {}, flushSync: {}, stopTurn: {})
        var cards = 0
        keeper.turnActivity(true) { cards += 1 }
        keeper.holdForSnapshot()
        keeper.didBecomeActive()
        keeper.turnActivity(true) { cards += 1 }
        expectEqual(tasks.begun, ["Assistant.Turn", "Assistant.Snapshot"], "no system card on default turn or background entry")
        expectEqual(cards, 1, "the ordinary activity is created once")
        keeper.turnActivity(false)

        keeper.turnActivity(true, mode: .continued, title: "检查订阅异常") { cards += 1 }
        expectEqual(tasks.continuedTitles, ["检查订阅异常"], "the system task uses the conversation title")
        expectEqual(tasks.begun.last, "Assistant.ContinuedTurn", "only opt-in requests continued processing")
        expectEqual(cards, 1, "no duplicate card while the system task is pending")
        let lateFallback = tasks.fallback
        tasks.fallback?()
        expectEqual(cards, 2, "a rejected request gets a normal activity")
        keeper.turnActivity(false)

        keeper.turnActivity(true, mode: .hidden) { cards += 1 }
        lateFallback?()
        expectEqual(tasks.begun.last, "Assistant.Turn", "hidden mode still requests finite background time")
        expectEqual(cards, 2, "hidden mode suppresses both new and late activities")
        keeper.turnActivity(false)
        tasks.grants = false
        keeper.turnActivity(true, mode: .hidden) { cards += 1 }
        expectEqual(cards, 2, "hidden mode does not show a fallback when background time is denied")
    }
}

suite("Background lease keeper") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-lease-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    try runMainActorAsync {
        let store = AssistantConversationStore(directory: dir)
        let tasks = FakeBackgroundTasks()
        var stopCalled = 0
        var conv = AssistantConversation(title: "后台测试")
        conv.messages.append(.user("hi"))

        let keeper = AssistantLeaseKeeper(background: tasks, store: store) {
            stopCalled += 1
            conv.messages.append(AssistantMessage(role: .assistant, note: "已停止"))
            store.save(conv)
        }

        // Normal turn lifecycle: lease stays held until store.flush finishes.
        var fileExistsOnEnd = false
        tasks.onEnd = { _ in
            fileExistsOnEnd = FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(conv.id.uuidString).json").path)
        }
        keeper.turnActivity(true)
        expectEqual(tasks.begun, ["Assistant.Turn"], "turn start acquires Assistant.Turn")
        expectEqual(keeper.activeLeaseCount, 1, "one lease held while running")
        store.save(conv)
        keeper.turnActivity(false)
        let released = await waitUntil { keeper.activeLeaseCount == 0 }
        check(released, "lease released after flush")
        check(fileExistsOnEnd, "disk write completed before background lease was released")
        expectEqual(tasks.strayEnds, 0, "no double end")

        // Turn expiration stops the turn and flushes before returning.
        var conv2 = AssistantConversation(title: "超时")
        conv2.messages.append(.user("long"))
        var onDiskAfterExpiry: AssistantConversation?
        let keeper2 = AssistantLeaseKeeper(background: tasks, store: store) {
            stopCalled += 1
            conv2.messages.append(AssistantMessage(role: .assistant, note: "已停止"))
            store.save(conv2)
        }
        tasks.onEnd = { _ in
            let url = dir.appendingPathComponent("\(conv2.id.uuidString).json")
            if let data = try? Data(contentsOf: url) {
                let dec = JSONDecoder()
                dec.dateDecodingStrategy = .iso8601
                onDiskAfterExpiry = try? dec.decode(AssistantConversation.self, from: data)
            }
        }
        keeper2.turnActivity(true)
        keeper2.holdForSnapshot()
        let turnLease = tasks.lease(named: "Assistant.Turn")!
        check(tasks.expire(turnLease), "expiration handler ended the turn lease synchronously")
        expectEqual(stopCalled, 1, "stopTurn called on expiration")
        expectEqual(onDiskAfterExpiry?.messages.last?.note, "已停止", "stopped message flushed to disk before ending lease")
        expectEqual(tasks.completionResults[turnLease], false, "expired turn reports failure")
        let snapshotsReleased = await waitUntil { keeper2.activeLeaseCount == 0 }
        check(snapshotsReleased, "snapshot releases separately after flush")
        expectEqual(tasks.strayEnds, 0, "no stray end calls")
    }
}

suite("Finishing and snapshot leases cannot expire a current turn") {
    try runMainActorAsync {
        let tasks = FakeBackgroundTasks()
        var stopCalled = 0
        let keeper = AssistantLeaseKeeper(background: tasks, flushAsync: {}, flushSync: {}) {
            stopCalled += 1
        }
        keeper.turnActivity(true)
        let finishing = tasks.lease(named: "Assistant.Turn")!
        keeper.turnActivity(false)
        keeper.turnActivity(true)
        let active = tasks.held.keys.first { $0 != finishing }!
        keeper.holdForSnapshot()
        let snapshot = tasks.lease(named: "Assistant.Snapshot")!

        keeper.reportTurnProgress()
        expectEqual(tasks.progressReports, [active], "progress belongs to the current turn")
        check(tasks.expire(finishing), "the finishing lease can expire")
        check(tasks.expire(snapshot), "the snapshot lease can expire")
        expectEqual(stopCalled, 0, "neither short lease stops the current turn")
        expectEqual(keeper.activeLeaseCount, 1, "the active turn keeps its lease")

        keeper.turnActivity(false, success: false)
        let released = await waitUntil { keeper.activeLeaseCount == 0 }
        check(released, "cancelled turn releases its lease")
        expectEqual(tasks.completionResults[active], false, "cancellation reports unsuccessful completion")
        expectEqual(tasks.strayEnds, 0, "pending flush tasks do not end a lease twice")
    }
}

suite("SSELineReader and LLMResponseStream preserve buffered bytes on disconnect") {
    var reader = SSELineReader()
    // Split UTF-8 "你" (E4 BD A0) across two chunks with CRLF line ending.
    let prefix = Data("data: {\"text\":\"".utf8)
    let niBytes: [UInt8] = [0xE4, 0xBD, 0xA0]
    let chunk1 = prefix + Data(niBytes.prefix(2))
    let chunk2 = Data(niBytes.suffix(1)) + Data("\"}\r\n\r\n".utf8)
    expectEqual(reader.push(chunk1), [], "incomplete line buffered")
    expectEqual(reader.push(chunk2), [#"data: {"text":"你"}"#, ""], "split UTF-8 + CRLF decoded across chunks")
    check(reader.finish() == nil, "empty buffer at EOF")

    // Test URLProtocol delivering finish_reason followed immediately by a network drop.
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockStreamURLProtocol.self]
    let session = URLSession(configuration: config)
    let ssePayload = Data("""
    data: {"choices":[{"index":0,"delta":{"content":"完整回答"},"finish_reason":null}]}

    data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

    """.utf8)
    MockStreamURLProtocol.nextStub = MockStreamURLProtocol.Stub(
        chunks: [ssePayload],
        errorAfterChunks: URLError(.networkConnectionLost)
    )

    try runMainActorAsync {
        let req = LLMRequest(endpoint: endpoint(.openAIChat), system: "", messages: [.user("hi")], tools: [])
        let urlReq = try LLMClient.urlRequest(for: req)
        var collectedText = ""
        var completed: LLMTurnResult?
        for try await event in LLMTransport.stream(urlReq, accumulator: OpenAIChatAccumulator(), session: session) {
            switch event {
            case .textDelta(let t): collectedText += t
            case .completed(let r): completed = r
            default: break
            }
        }
        expectEqual(collectedText, "完整回答", "buffered text delivered before disconnect")
        expectEqual(completed?.stopReason, .endTurn, "turn completed cleanly because finish_reason already arrived")

        // Slow consumer: data arrives and the task errors BEFORE chunks are read.
        MockStreamURLProtocol.nextStub = MockStreamURLProtocol.Stub(
            chunks: [Data("abc".utf8)],
            errorAfterChunks: URLError(.networkConnectionLost)
        )
        let rawReq = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        let stream = try await LLMResponseStream.open(session, rawReq)
        try await Task.sleep(nanoseconds: 150_000_000)
        var rawData = Data()
        var caughtError: URLError?
        do {
            for try await chunk in stream.chunks { rawData.append(chunk) }
        } catch let error as URLError {
            caughtError = error
        }
        expectEqual(String(decoding: rawData, as: UTF8.self), "abc", "slow consumer still receives all data before the error")
        expectEqual(caughtError?.code, .networkConnectionLost, "terminal error still surfaces after buffered chunks")
    }
}

suite("SSE idle watchdog and terminal events do not wait for a socket close") {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockStreamURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let request = LLMRequest(endpoint: endpoint(.openAIChat), system: "", messages: [.user("hi")], tools: [])
    try runMainActorAsync {
        MockStreamURLProtocol.nextStub = .init(chunks: [Data(": heartbeat\n\n".utf8)], holdOpen: true)
        do {
            for try await _ in LLMClient.stream(request, session: session, control: .init(idleTimeout: 0.1)) {}
            check(false, "a stuck stream must surface a retryable error")
        } catch LLMError.stream(let reason) {
            check(reason.contains("长时间"), "watchdog reports a stalled generation, not a user stop")
        }
        let terminal = #"data: {"choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}"#
        MockStreamURLProtocol.nextStub = .init(chunks: [Data((terminal + "\n\n").utf8)], holdOpen: true)
        var result: LLMTurnResult?
        for try await event in LLMClient.stream(request, session: session, control: .init(idleTimeout: 0.5)) {
            if case .completed(let value) = event { result = value }
        }
        expectEqual(result?.blocks.first?.text, "done", "terminal marker closes a still-open stream")
    }
}

suite("Responses background generation recovers the same response after disconnect") {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockStreamURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let endpoint = endpoint(.openAIResponses, base: "https://relay-provider.invalid/custom/responses")
    let request = LLMRequest(endpoint: endpoint, system: "", messages: [.user("hi")], tools: [], background: true)
    let body = try JSONValue.parse(LLMClient.urlRequest(for: request).httpBody ?? Data())
    expectEqual(body["background"], true, "creates a server-side response")
    expectEqual(body["stream"], true, "still streams visible text")

    let initial = Data("""
    data: {"type":"response.created","response":{"id":"resp_test","status":"in_progress"}}

    data: {"type":"response.output_text.delta","delta":"你好"}

    """.utf8)
    let final = Data(#"{"id":"resp_test","status":"completed","model":"m","output":[{"type":"message","content":[{"type":"output_text","text":"你好，完整回答"}]}]}"#.utf8)
    MockStreamURLProtocol.nextStub = .init(chunks: [initial], errorAfterChunks: URLError(.networkConnectionLost))

    try runMainActorAsync {
        let events = LLMClient.stream(request, session: session, onBackgroundResponse: { id in
            await MainActor.run {
                expectEqual(id, "resp_test", "checkpoints the provider's ID before attempting recovery")
                MockStreamURLProtocol.nextStub = .init(
                    headers: ["Content-Type": "application/json"], chunks: [final],
                    expectedResource: ("GET", "/custom/responses/resp_test")
                )
            }
        })
        var visible = ""
        var completed: LLMTurnResult?
        for try await event in events {
            if case .textDelta(let text) = event { visible += text }
            if case .completed(let result) = event { completed = result }
        }
        expectEqual(visible, "你好", "streamed prefix survives the disconnect")
        expectEqual(completed?.blocks.map(\.text), ["你好，完整回答"], "fetches the authoritative full reply")

        let control = LLMStreamControl()
        MockStreamURLProtocol.nextStub = .init(chunks: [initial], holdOpen: true)
        var recovered = 0
        let warm = LLMClient.stream(request, session: session, control: control, onBackgroundResponse: { _ in
            await MainActor.run {
                MockStreamURLProtocol.nextStub = .init(
                    headers: ["Content-Type": "application/json"], chunks: [final],
                    expectedResource: ("GET", "/custom/responses/resp_test"))
            }
        })
        for try await event in warm {
            if case .textDelta = event { control.recoverByID() }
            if case .completed(let result) = event {
                recovered += 1
                expectEqual(result.blocks.first?.text, "你好，完整回答", "foregrounding replaces the partial reply")
            }
        }
        expectEqual(recovered, 1, "only one reader commits the recovered response")

        MockStreamURLProtocol.nextStub = .init(status: 503, chunks: [])
        do {
            _ = try await LLMClient.resumeBackgroundResponse("resp_test", endpoint: endpoint, session: session)
            check(false, "failed read should throw")
        } catch let failure as LLMError {
            guard case .http(status: 503, message: _) = failure else { throw failure }
        }

        MockStreamURLProtocol.nextStub = .init(status: 404, chunks: [])
        do {
            _ = try await LLMClient.resumeBackgroundResponse("resp_test", endpoint: endpoint, session: session)
            check(false, "missing response should throw")
        } catch LLMError.stream {
            // Retry can succeed after restoring the key for the correct OpenAI project.
        }

        MockStreamURLProtocol.nextStub = .init(
            headers: ["Content-Type": "application/json"], chunks: [final],
            expectedResource: ("POST", "/custom/responses/resp_test/cancel")
        )
        try await LLMClient.cancelBackgroundResponse("resp_test", endpoint: endpoint, session: session)

        MockStreamURLProtocol.nextStub = .init(headers: ["Content-Type": "application/json"],
                                               chunks: [Data(#"{"id":"resp_test","status":"in_progress"}"#.utf8)])
        do {
            try await LLMClient.cancelBackgroundResponse("resp_test", endpoint: endpoint, session: session)
            check(false, "a running response was not cancelled")
        } catch LLMError.stream {
            check(true, "HTTP success alone does not confirm cancellation")
        }
    }
}

print(failures == 0 ? "\nPASS: \(checks) checks" : "\nFAIL: \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
