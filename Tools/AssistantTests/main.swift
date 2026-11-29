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

print(failures == 0 ? "\nPASS: \(checks) checks" : "\nFAIL: \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
