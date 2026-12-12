// A scripted model server for the assistant's end-to-end tests. It speaks the three
// protocols Relay supports, streaming over SSE exactly as the real services do:
//
//   POST /__e2e/llm/v1/chat/completions   OpenAI Chat Completions
//   POST /__e2e/llm/v1/responses          OpenAI Responses
//   POST /__e2e/llm/v1/messages           Anthropic Messages
//   GET  /__e2e/llm/v1/models             model list (OpenAI and Anthropic shape)
//   GET  /__e2e/llm/log                   requests received since the last reset
//
// Every protocol plays the same script, keyed on the user's question:
//   "收藏" / "favorite"   → call search_apps({favorites_only: true}), then list what it returned
//   "改成" / "set number" → call save_data(e2e_number = the number asked for, else "5"), then report the tool's result
//   "导出" / "export"     → call export_file(e2e-export.json from two data keys), then report it
//   "照片" / "photo"      → no tool: say how many images (and of which type) the message carried
//   other   → a plain reply
// The key must be "e2e-key"; anything else gets the provider's 401 error body.

const KEY = "e2e-key";
let requests = [];
const backgroundResponses = new Map();

export function resetLLM() {
  requests = [];
  backgroundResponses.clear();
}

export function handleLLM(request, response, pathname, body) {
  if (!pathname.startsWith("/__e2e/llm")) return false;
  const route = pathname.slice("/__e2e/llm".length);
  const json = (status, value) => {
    response.writeHead(status, { "Content-Type": "application/json; charset=utf-8" });
    response.end(JSON.stringify(value));
  };

  if (route === "/log") {
    json(200, requests);
    return true;
  }
  const anthropic = route.startsWith("/v1/messages") || (route === "/v1/models" && request.headers["x-api-key"]);
  const authorized = anthropic
    ? request.headers["x-api-key"] === KEY && Boolean(request.headers["anthropic-version"])
    : request.headers.authorization === `Bearer ${KEY}`;
  if (!authorized) {
    json(401, anthropic
      ? { type: "error", error: { type: "authentication_error", message: "invalid x-api-key" } }
      : { error: { message: "Incorrect API key provided", type: "invalid_request_error", code: "invalid_api_key" } });
    return true;
  }
  if (route === "/v1/models") {
    json(200, { data: [{ id: "e2e-model", type: "model" }, { id: "e2e-other", type: "model" }] });
    return true;
  }

  const headers = {};
  for (const name of ["authorization", "x-api-key", "anthropic-version", "anthropic-beta", "accept"]) {
    if (request.headers[name]) headers[name] = request.headers[name];
  }
  requests.push({ path: route, headers, body });

  if (request.method === "GET" && route.startsWith("/v1/responses/")) {
    const stored = backgroundResponses.get(route.split("/").pop());
    if (!stored) {
      json(404, { error: { message: "Response not found" } });
    } else if (Date.now() < stored.readyAt) {
      json(200, { ...stored.result, status: "in_progress", output: [] });
    } else {
      json(200, stored.result);
    }
    return true;
  }

  const protocol = { "/v1/chat/completions": chat, "/v1/responses": responses, "/v1/messages": messages }[route];
  if (!protocol) {
    json(404, { error: { message: `no route ${route}` } });
    return true;
  }
  response.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-cache" });
  protocol(body, response).catch((error) => {
    console.error(error);
    response.end();
  });
  return true;
}

// MARK: - Script

/** The text of a message's content: a string, or the text parts of a part list. */
function textOf(content) {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content.filter((part) => ["text", "input_text"].includes(part.type)).map((part) => part.text).join("\n");
}

/** The images a user message carries, as their media types, in any protocol's shape. */
function imagesOf(content) {
  if (!Array.isArray(content)) return [];
  return content.flatMap((part) => {
    if (part.type === "image" && part.source?.data) return [part.source.media_type];
    const url = part.type === "image_url" ? part.image_url?.url : part.type === "input_image" ? part.image_url : null;
    const match = /^data:([^;]+);base64,./.exec(url ?? "");
    return match ? [match[1]] : [];
  });
}

/** What to answer: `{ thinking, text, call }` or `{ text }`. */
function plan(question, results, images = []) {
  if (question.includes("Reply with exactly")) return { text: "OK" };
  if (/收藏|favorite/i.test(question)) {
    if (results.length === 0) {
      return { thinking: "先查询收藏的应用。", text: "我先查一下你的收藏。", call: { name: "search_apps", input: { favorites_only: true } } };
    }
    const apps = JSON.parse(results[0]).apps ?? [];
    return {
      text: [
        "## 收藏的应用",
        "",
        `收藏共 ${apps.length} 个：`,
        "",
        ...apps.map((app) => `- **${app.name}** — \`${app.id}\``),
        "",
        "| 应用 | 订阅 |",
        "|:---|:---|",
        ...apps.map((app) => `| ${app.name} | ${app.subscription || "-"} |`),
        "",
        "读取数据的脚本示例：",
        "",
        "```javascript",
        "const $ = new Env('e2e')",
        "const value = $.getdata('e2e_number')",
        "console.log(`e2e_number = ${value}`)",
        "$.done()",
        "```",
      ].join("\n"),
    };
  }
  if (/改成|set number/i.test(question)) {
    const value = /(?:改成|set number to)\s*(\d+)/i.exec(question)?.[1] ?? "5";
    if (results.length === 0) {
      return { text: `好的，我来把数字设置改成 ${value}。`, call: { name: "save_data", input: { items: [{ key: "e2e_number", value }] } } };
    }
    const refused = results[0].startsWith("错误") || results[0].includes("拒绝");
    return { text: refused ? `未修改：${results[0]}` : `已改为 ${value}，修改完成。` };
  }
  if (/导出|export/i.test(question)) {
    if (results.length === 0) {
      return { text: "我来导出这两个数据键。", call: { name: "export_file", input: { filename: "e2e-export.json", data_keys: ["e2e_number", "e2e_cookie"] } } };
    }
    const result = JSON.parse(results[0]);
    return { text: result.file ? `已导出 ${result.file}（${result.bytes} 字节）。` : `导出失败：${results[0]}` };
  }
  if (/照片|photo/i.test(question)) {
    return { text: images.length ? `收到 ${images.length} 张图片（${[...new Set(images)].join("、")}）。` : "没有收到图片。" };
  }
  return { text: "你好，这是 E2E 模拟回复。" };
}

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/** Text in small pieces, so the client really streams. */
function pieces(text, size = 6) {
  const out = [];
  for (let i = 0; i < text.length; i += size) out.push(text.slice(i, i + size));
  return out;
}

function sse(response, data, event) {
  if (event) response.write(`event: ${event}\n`);
  response.write(`data: ${typeof data === "string" ? data : JSON.stringify(data)}\n\n`);
}

// MARK: - OpenAI Chat Completions

async function chat(body, response) {
  const list = body.messages ?? [];
  const last = list.map((m) => m.role).lastIndexOf("user");
  const question = textOf(list[last]?.content);
  const results = list.slice(last + 1).filter((m) => m.role === "tool").map((m) => String(m.content));
  const step = plan(question, results, imagesOf(list[last]?.content));
  const chunk = (delta, finish = null) => ({ id: "chatcmpl-e2e", object: "chat.completion.chunk", model: body.model,
    choices: [{ index: 0, delta, finish_reason: finish }] });

  if (step.thinking) {
    for (const piece of pieces(step.thinking)) { sse(response, chunk({ reasoning_content: piece })); await pause(10); }
  }
  for (const piece of pieces(step.text)) { sse(response, chunk({ content: piece })); await pause(10); }
  if (step.call) {
    if (question.startsWith("Background ")) await pause(3000);
    sse(response, chunk({ tool_calls: [{ index: 0, id: "call_e2e_1", type: "function", function: { name: step.call.name, arguments: "" } }] }));
    for (const piece of pieces(JSON.stringify(step.call.input), 9)) {
      sse(response, chunk({ tool_calls: [{ index: 0, function: { arguments: piece } }] }));
      await pause(10);
    }
  }
  sse(response, chunk({}, step.call ? "tool_calls" : "stop"));
  sse(response, "[DONE]");
  response.end();
}

// MARK: - OpenAI Responses

async function responses(body, response) {
  const input = body.input ?? [];
  const last = input.map((item) => item.role).lastIndexOf("user");
  const question = textOf(input[last]?.content);
  const results = input.slice(last + 1).filter((item) => item.type === "function_call_output").map((item) => String(item.output));
  const step = plan(question, results, imagesOf(input[last]?.content));
  const output = [];
  const send = (type, fields) => sse(response, { type, ...fields }, type);

  if (body.background && question === "Background response recovery") {
    const id = "resp_e2e_background";
    const result = { id, model: body.model, status: "completed", output: [{
      type: "message", id: "msg_e2e_background", role: "assistant", status: "completed",
      content: [{ type: "output_text", text: "Background response recovered.", annotations: [] }],
    }] };
    backgroundResponses.set(id, { result, readyAt: Date.now() + 3000 });
    send("response.created", { sequence_number: 0, response: { id, model: body.model, status: "in_progress", output: [] } });
    send("response.output_item.added", { sequence_number: 1, output_index: 0, item: { ...result.output[0], content: [] } });
    send("response.output_text.delta", { sequence_number: 2, output_index: 0, content_index: 0,
      item_id: "msg_e2e_background", delta: "Background response started." });
    // Keep the original stream open. Only a GET can return the result, warm or cold.
    return;
  }

  send("response.created", { response: { id: "resp_e2e", model: body.model, status: "in_progress", output: [] } });
  const message = { type: "message", id: "msg_e2e", role: "assistant", status: "completed",
    content: [{ type: "output_text", text: step.text, annotations: [] }] };
  send("response.output_item.added", { output_index: 0, item: { ...message, content: [] } });
  for (const piece of pieces(step.text)) {
    send("response.output_text.delta", { item_id: "msg_e2e", output_index: 0, content_index: 0, delta: piece });
    await pause(10);
  }
  send("response.output_item.done", { output_index: 0, item: message });
  output.push(message);

  if (step.call) {
    const args = JSON.stringify(step.call.input);
    const call = { type: "function_call", id: "fc_e2e", call_id: "call_e2e_1", name: step.call.name, arguments: args, status: "completed" };
    send("response.output_item.added", { output_index: 1, item: { ...call, arguments: "" } });
    for (const piece of pieces(args, 9)) {
      send("response.function_call_arguments.delta", { item_id: "fc_e2e", output_index: 1, delta: piece });
      await pause(10);
    }
    send("response.output_item.done", { output_index: 1, item: call });
    output.push(call);
  }
  send("response.completed", { response: { id: "resp_e2e", model: body.model, status: "completed", output } });
  response.end();
}

// MARK: - Anthropic Messages

async function messages(body, response) {
  const list = body.messages ?? [];
  const blocks = (message) => (Array.isArray(message.content) ? message.content : [{ type: "text", text: String(message.content) }]);
  let last = -1;
  list.forEach((message, index) => {
    if (message.role === "user" && blocks(message).some((block) => block.type === "text")) last = index;
  });
  const question = blocks(list[last] ?? { content: "" }).filter((b) => b.type === "text").map((b) => b.text).join("\n");
  const results = list.slice(last + 1).flatMap((message) => (message.role === "user" ? blocks(message) : []))
    .filter((block) => block.type === "tool_result")
    .map((block) => (typeof block.content === "string" ? block.content : JSON.stringify(block.content)));
  const step = plan(question, results, imagesOf(list[last]?.content));
  const send = (type, fields) => sse(response, { type, ...fields }, type);

  send("message_start", { message: { id: "msg_e2e", type: "message", role: "assistant", model: body.model, content: [],
    stop_reason: null, usage: { input_tokens: 10, output_tokens: 1 } } });
  let index = 0;
  if (step.thinking) {
    send("content_block_start", { index, content_block: { type: "thinking", thinking: "", signature: "" } });
    for (const piece of pieces(step.thinking)) {
      send("content_block_delta", { index, delta: { type: "thinking_delta", thinking: piece } });
      await pause(10);
    }
    send("content_block_delta", { index, delta: { type: "signature_delta", signature: "e2e-sig" } });
    send("content_block_stop", { index });
    index += 1;
  }
  send("ping", {});
  send("content_block_start", { index, content_block: { type: "text", text: "" } });
  for (const piece of pieces(step.text)) {
    send("content_block_delta", { index, delta: { type: "text_delta", text: piece } });
    await pause(10);
  }
  send("content_block_stop", { index });
  index += 1;
  if (step.call) {
    send("content_block_start", { index, content_block: { type: "tool_use", id: "toolu_e2e_1", name: step.call.name, input: {} } });
    for (const piece of pieces(JSON.stringify(step.call.input), 9)) {
      send("content_block_delta", { index, delta: { type: "input_json_delta", partial_json: piece } });
      await pause(10);
    }
    send("content_block_stop", { index });
  }
  send("message_delta", { delta: { stop_reason: step.call ? "tool_use" : "end_turn", stop_sequence: null }, usage: { output_tokens: 20 } });
  send("message_stop", {});
  response.end();
}
