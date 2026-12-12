//
//  AssistantTools.swift
//  Relay
//
//  The tools the assistant may call, and their implementations against BoxJS.
//  Reads run freely; anything that overwrites data or executes code waits for the
//  user's approval in the chat (see `requiresApproval`).
//

import Foundation

struct AssistantToolOutcome {
    let output: String
    let isError: Bool
    /// Some writes report a provisional success when BoxJS's response is unavailable.
    var confirmsSuccess = true
    /// A file the tool produced, for the user to open or share.
    var file: AssistantFile?

    static func error(_ message: String) -> AssistantToolOutcome {
        AssistantToolOutcome(output: "错误：\(message)", isError: true)
    }
}

@MainActor
final class AssistantToolbox {
    private let boxModel: BoxJsViewModel
    private var lastRefresh: Date? {
        didSet { refreshedURL = NetworkProvider.expectedBoxURL ?? ApiManager.shared.baseURL }
    }
    private var refreshedURL: String?

    /// Where the conversation's files are, for the file tools. Set before each run.
    struct FileContext {
        let conversationID: UUID
        let attachments: [AssistantFile]
        let store: AssistantFileStore
    }

    var fileContext: FileContext?

    /// Upper bound for one tool result sent back to the model.
    private static let maxOutputCharacters = 24_000

    init(boxModel: BoxJsViewModel) {
        self.boxModel = boxModel
    }

    // MARK: - Catalog

    struct Info {
        let title: String
        let icon: String
        let requiresApproval: Bool
    }

    /// The tools that change data or run code, in catalog order: each asks first unless
    /// the user set it to always allow (or always deny) in the settings.
    nonisolated static var approvalToolNames: [String] {
        specs.map(\.name).filter { info(for: $0).requiresApproval }
    }

    nonisolated static func info(for name: String) -> Info {
        switch name {
        case "get_environment": return Info(title: "查看环境", icon: "info.circle", requiresApproval: false)
        case "search_apps": return Info(title: "搜索应用", icon: "magnifyingglass", requiresApproval: false)
        case "get_app": return Info(title: "查看应用", icon: "app.badge", requiresApproval: false)
        case "list_subscriptions": return Info(title: "查看订阅", icon: "square.stack", requiresApproval: false)
        case "read_data": return Info(title: "读取数据", icon: "cylinder", requiresApproval: false)
        case "list_backups": return Info(title: "查看备份", icon: "archivebox", requiresApproval: false)
        case "fetch_url": return Info(title: "读取网页", icon: "globe", requiresApproval: false)
        case "set_favorite": return Info(title: "收藏应用", icon: "star", requiresApproval: false)
        case "refresh_subscriptions": return Info(title: "刷新订阅", icon: "arrow.clockwise", requiresApproval: false)
        case "create_backup": return Info(title: "创建备份", icon: "externaldrive.badge.plus", requiresApproval: false)
        case "save_data": return Info(title: "写入数据", icon: "square.and.pencil", requiresApproval: true)
        case "update_app_settings": return Info(title: "修改设置", icon: "slider.horizontal.3", requiresApproval: true)
        case "run_app_script": return Info(title: "运行脚本", icon: "play.circle", requiresApproval: true)
        case "run_script_code": return Info(title: "运行代码", icon: "chevron.left.forwardslash.chevron.right", requiresApproval: true)
        case "add_subscription": return Info(title: "添加订阅", icon: "plus.square.on.square", requiresApproval: true)
        case "apply_session": return Info(title: "应用会话", icon: "person.crop.circle.badge.checkmark", requiresApproval: true)
        case "read_attachment": return Info(title: "读取附件", icon: "paperclip", requiresApproval: false)
        case "export_file": return Info(title: "导出文件", icon: "square.and.arrow.up", requiresApproval: false)
        default: return Info(title: name, icon: "wrench.and.screwdriver", requiresApproval: true)
        }
    }

    nonisolated static let specs: [LLMToolSpec] = [
        LLMToolSpec(
            name: "get_environment",
            description: "获取 BoxJS 运行环境概况：代理工具、BoxJS 版本、应用/订阅/收藏/会话/备份数量和用户昵称。回答涉及环境或整体情况时先调用它。",
            parameters: ["type": "object", "properties": [:]]
        ),
        LLMToolSpec(
            name: "search_apps",
            description: "按关键字搜索 BoxJS 应用（匹配 id、名称、作者、描述和数据键），或列出收藏的应用。返回每个应用的 id、名称、所属订阅、设置项/脚本/会话数量。查看或操作某个应用前先用它找到准确的 app_id。",
            parameters: [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "关键字，留空则列出全部（或全部收藏）"],
                    "favorites_only": ["type": "boolean", "description": "只返回已收藏的应用"],
                    "limit": ["type": "integer", "description": "最多返回条数，默认 30，最大 100"],
                ],
            ]
        ),
        LLMToolSpec(
            name: "get_app",
            description: "获取一个应用的完整信息：描述、设置项（id、类型、当前值、可选项）、脚本列表、数据键及当前值、会话列表。",
            parameters: [
                "type": "object",
                "properties": [
                    "app_id": ["type": "string", "description": "应用 id（来自 search_apps）"],
                ],
                "required": ["app_id"],
            ]
        ),
        LLMToolSpec(
            name: "list_subscriptions",
            description: "列出所有应用订阅：名称、地址、作者、应用数量、更新时间，以及订阅数据中的异常数量。",
            parameters: ["type": "object", "properties": [:]]
        ),
        LLMToolSpec(
            name: "read_data",
            description: "从 BoxJS 实时读取若干数据键的值（脚本通过 $.getdata 读取的就是这些键）。值可能包含 Cookie、Token 等敏感信息。",
            parameters: [
                "type": "object",
                "properties": [
                    "keys": ["type": "array", "items": ["type": "string"], "description": "数据键列表，最多 20 个"],
                ],
                "required": ["keys"],
            ]
        ),
        LLMToolSpec(
            name: "list_backups",
            description: "列出 BoxJS 全局备份（id、名称、创建时间）。",
            parameters: ["type": "object", "properties": [:]]
        ),
        LLMToolSpec(
            name: "fetch_url",
            description: "通过 HTTP GET 读取一个网址的文本内容，例如脚本源码、订阅 JSON 或说明文档。仅支持 http/https。",
            parameters: [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "要读取的网址"],
                    "max_chars": ["type": "integer", "description": "最多返回的字符数，默认 20000，最大 60000"],
                ],
                "required": ["url"],
            ]
        ),
        LLMToolSpec(
            name: "set_favorite",
            description: "收藏或取消收藏一个应用（收藏的应用显示在首页）。",
            parameters: [
                "type": "object",
                "properties": [
                    "app_id": ["type": "string", "description": "应用 id"],
                    "favorite": ["type": "boolean", "description": "true 收藏，false 取消收藏"],
                ],
                "required": ["app_id", "favorite"],
            ]
        ),
        LLMToolSpec(
            name: "refresh_subscriptions",
            description: "重新拉取订阅。给出 url 只刷新该订阅，否则刷新全部。",
            parameters: [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "订阅地址；留空刷新全部"],
                ],
            ]
        ),
        LLMToolSpec(
            name: "create_backup",
            description: "为当前全部 BoxJS 数据创建一个全局备份。修改大量数据前建议先备份。",
            parameters: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "备份名称，可选"],
                ],
            ]
        ),
        LLMToolSpec(
            name: "save_data",
            description: "写入一个或多个 BoxJS 数据键。值以文本保存（与网页端一致）；对象或数组会序列化为 JSON 文本。写入空字符串即清空该键。需要用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "items": [
                        "type": "array",
                        "description": "要写入的键值对，最多 20 个",
                        "items": [
                            "type": "object",
                            "properties": [
                                "key": ["type": "string"],
                                "value": ["description": "要写入的值"],
                            ],
                            "required": ["key", "value"],
                        ],
                    ],
                ],
                "required": ["items"],
            ]
        ),
        LLMToolSpec(
            name: "update_app_settings",
            description: "修改应用的设置项。values 的键必须是该应用设置项的 id（来自 get_app）；布尔值写 true/false，多选写数组。需要用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "app_id": ["type": "string", "description": "应用 id"],
                    "values": ["type": "object", "description": "设置项 id 到新值的映射"],
                ],
                "required": ["app_id", "values"],
            ]
        ),
        LLMToolSpec(
            name: "run_app_script",
            description: "通过 BoxJS 运行应用自带的脚本并返回输出。script 可以是脚本名称、序号（从 0 开始，对应 get_app 返回的 scripts）或地址；省略时运行应用的主脚本。需要用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "app_id": ["type": "string", "description": "应用 id"],
                    "script": ["type": "string", "description": "脚本名称、序号或地址，可选"],
                ],
                "required": ["app_id"],
            ]
        ),
        LLMToolSpec(
            name: "run_script_code",
            description: "在 BoxJS 的代理工具环境中运行一段 JavaScript。可使用 Env.js 风格 API（const $ = new Env('name'); $.getdata/$.setdata/$.msg/$.log），必须调用 $.done()。console.log 的内容会作为输出返回。需要用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "code": ["type": "string", "description": "完整的 JavaScript 代码"],
                ],
                "required": ["code"],
            ]
        ),
        LLMToolSpec(
            name: "add_subscription",
            description: "通过地址添加一个应用订阅（BoxJS 订阅 JSON 的原始文件地址）。需要用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "订阅地址，http 或 https"],
                ],
                "required": ["url"],
            ]
        ),
        LLMToolSpec(
            name: "apply_session",
            description: "把应用的某个已保存会话应用为当前数据（会覆盖该应用当前的数据键）。需要用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "app_id": ["type": "string", "description": "应用 id"],
                    "session_id": ["type": "string", "description": "会话 id（来自 get_app）"],
                ],
                "required": ["app_id", "session_id"],
            ]
        ),
        LLMToolSpec(
            name: "read_attachment",
            description: "分段读取用户发送的文本或 PDF 附件。附件内容超过 30000 字符时消息里只附带开头部分，用它读取其余内容。图片附件已直接发送给你，不需要读取。",
            parameters: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "附件文件名（<attachment> 标签里的 name）"],
                    "offset": ["type": "integer", "description": "从第几个字符开始，默认 0"],
                    "length": ["type": "integer", "description": "读取的字符数，默认 20000，最大 50000"],
                ],
                "required": ["name"],
            ]
        ),
        LLMToolSpec(
            name: "export_file",
            description: "生成一个文件交给用户，\(AssistantPrompt.fileDestination)。用户要文件、要导出、要保存脚本或配置时使用，不要只把内容贴在回复里。三种来源选一种：content 为你写好的文本（脚本、配置、报告、CSV 等）；data_keys 把 BoxJS 中这些数据键的当前值导出为 JSON；backup_id 导出一份全局备份的完整 JSON。后两种直接从 BoxJS 读取写入文件，不经过你。",
            parameters: [
                "type": "object",
                "properties": [
                    "filename": ["type": "string", "description": "文件名，带扩展名，如 jd_cookie.js、sessions.json、report.md"],
                    "content": ["type": "string", "description": "文件的文本内容"],
                    "data_keys": ["type": "array", "items": ["type": "string"], "description": "要导出的数据键，最多 50 个"],
                    "backup_id": ["type": "string", "description": "要导出的全局备份 id（来自 list_backups）"],
                ],
                "required": ["filename"],
            ]
        ),
    ]

    /// A few words about a call's arguments, for its card in the chat.
    nonisolated static func brief(for call: AssistantToolCall) -> String? {
        guard let object = JSONValue.toolArguments(call.arguments) else { return nil }
        let args = JSONFields(object)
        switch call.name {
        case "search_apps":
            if let query = args.trimmedString("query") { return "“\(query)”" }
            return args.bool("favorites_only") == true ? "收藏的应用" : "全部应用"
        case "get_app", "set_favorite", "run_app_script", "update_app_settings", "apply_session":
            return args.string("app_id")
        case "read_data":
            return (object["keys"]?.arrayValue ?? []).compactMap(\.scalarText).joined(separator: ", ")
        case "save_data":
            return (object["items"]?.arrayValue ?? []).compactMap { $0["key"]?.scalarText }.joined(separator: ", ")
        case "fetch_url", "add_subscription", "refresh_subscriptions":
            return args.string("url")
        case "run_script_code":
            return args.string("code")?.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { $0.trimmingCharacters(in: .whitespaces) }
        case "create_backup":
            return args.string("name")
        case "read_attachment":
            return args.string("name")
        case "export_file":
            return args.string("filename")
        default:
            return nil
        }
    }

    // MARK: - Approval summary

    /// One line telling the user what an approval would allow.
    func approvalSummary(for call: AssistantToolCall) -> String {
        let args = JSONFields(JSONValue.toolArguments(call.arguments) ?? [:])
        let appName = args.string("app_id").map { id in boxModel.cachedApps.first { $0.id == id }?.name ?? id }
        switch call.name {
        case "save_data":
            let keys = (args["items"]?.arrayValue ?? []).compactMap { $0["key"]?.scalarText }
            return "写入 \(keys.count) 个数据键：\(keys.prefix(5).joined(separator: "、"))\(keys.count > 5 ? " 等" : "")"
        case "update_app_settings":
            let count = args["values"]?.objectValue?.count ?? 0
            return "修改「\(appName ?? "应用")」的 \(count) 项设置"
        case "run_app_script":
            let script = args.string("script").map { "：\($0)" } ?? "的主脚本"
            return "运行「\(appName ?? "应用")」\(script)"
        case "run_script_code":
            let lines = (args.string("code") ?? "").split(separator: "\n", omittingEmptySubsequences: false).count
            return "在代理工具中运行一段脚本（\(lines) 行）"
        case "add_subscription":
            return "添加订阅：\(args.string("url") ?? "")"
        case "apply_session":
            let sessionID = args.string("session_id") ?? ""
            let name = boxModel.boxData.sessions.first { $0.id == sessionID }?.name ?? sessionID
            return "将「\(appName ?? "应用")」切换到会话「\(name)」，当前数据会被覆盖"
        default:
            return Self.info(for: call.name).title
        }
    }

    // MARK: - Dispatch

    func execute(_ call: AssistantToolCall, expectedBoxURL: String? = nil) async -> AssistantToolOutcome {
        await NetworkProvider.$expectedBoxURL.withValue(expectedBoxURL) { await dispatch(call) }
    }

    private func dispatch(_ call: AssistantToolCall) async -> AssistantToolOutcome {
        guard let object = JSONValue.toolArguments(call.arguments) else {
            return .error("参数不是合法的 JSON 对象：\(clip(call.arguments, 200))")
        }
        let args = JSONFields(object)
        do {
            try checkExecutionTarget()
            switch call.name {
            case "get_environment": return try await getEnvironment()
            case "search_apps": return try await searchApps(args)
            case "get_app": return try await getApp(args)
            case "list_subscriptions": return try await listSubscriptions()
            case "read_data": return try await readData(args)
            case "list_backups": return try await listBackups()
            case "fetch_url": return try await fetchURL(args)
            case "set_favorite": return try await setFavorite(args)
            case "refresh_subscriptions": return try await refreshSubscriptions(args)
            case "create_backup": return try await createBackup(args)
            case "save_data": return try await saveData(args)
            case "update_app_settings": return try await updateSettings(args)
            case "run_app_script": return try await runAppScript(args)
            case "run_script_code": return try await runScriptCode(args)
            case "add_subscription": return try await addSubscription(args)
            case "apply_session": return try await applySession(args)
            case "read_attachment": return try readAttachment(args)
            case "export_file": return try await exportFile(args)
            default: return .error("未知工具 \(call.name)")
            }
        } catch let error as ToolError {
            return .error(error.message)
        } catch {
            return .error((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private struct ToolError: Error {
        let message: String
    }

    private func checkExecutionTarget() throws {
        try Task.checkCancellation()
        if let expected = NetworkProvider.expectedBoxURL, expected != ApiManager.shared.baseURL {
            throw ToolError(message: "BoxJS 地址已更改，工具未执行。")
        }
    }

    // MARK: - Reads

    private func getEnvironment() async throws -> AssistantToolOutcome {
        let data = try await freshBoxData()
        let favorites = boxModel.favApps.map(\.name)
        return ok([
            "proxy_tool": .string(data.syscfgs?.env ?? "未知"),
            "available_tools": .array((data.syscfgs?.envs ?? []).map { .string($0.id) }),
            "boxjs_version": .string(data.syscfgs?.version ?? "未知"),
            "boxjs_version_type": .string(data.syscfgs?.versionType ?? ""),
            "user_name": .string(data.usercfgs?.name ?? ""),
            "app_count": .number(Double(boxModel.cachedApps.count)),
            "subscription_count": .number(Double(boxModel.cachedAppSubSummaries.count)),
            "favorite_apps": .array(favorites.map(JSONValue.string)),
            "session_count": .number(Double(data.sessions.count)),
            "backup_count": .number(Double(data.globalbaks?.count ?? 0)),
            "data_key_count": .number(Double(data.datas.count)),
        ])
    }

    private func searchApps(_ args: JSONFields) async throws -> AssistantToolOutcome {
        let data = try await freshBoxData()
        let query = (args.string("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let favoritesOnly = args.bool("favorites_only") ?? false
        let limit = min(max(Int(args.number("limit") ?? 30), 1), 100)
        let subscriptionNames = subscriptionNamesByApp(data)

        let pool = favoritesOnly ? boxModel.favApps : boxModel.cachedApps
        let matches = query.isEmpty ? pool : pool.filter { app in
            let haystack = [app.id, app.name, app.author, app.desc ?? "", (app.descs ?? []).joined(separator: " "),
                            (app.keys ?? []).joined(separator: " ")]
                .joined(separator: "\n").lowercased()
            return haystack.contains(query)
        }
        let sessionCounts = Dictionary(grouping: data.sessions, by: \.appId).mapValues(\.count)
        let results: [JSONValue] = matches.prefix(limit).map { app in
            [
                "id": .string(app.id),
                "name": .string(app.name),
                "author": .string(app.author),
                "subscription": .string(subscriptionNames[app.id] ?? ""),
                "is_favorite": .bool(app.isFav ?? false),
                "summary": .string(clip(plainText(app.desc ?? app.descs?.first ?? ""), 120)),
                "settings": .number(Double(app.settings?.count ?? 0)),
                "scripts": .number(Double((app.scripts?.count ?? 0) + (app.script == nil ? 0 : 1))),
                "sessions": .number(Double(sessionCounts[app.id] ?? 0)),
            ]
        }
        return ok(["total": .number(Double(matches.count)), "returned": .number(Double(results.count)), "apps": .array(results)])
    }

    private func getApp(_ args: JSONFields) async throws -> AssistantToolOutcome {
        let data = try await freshBoxData()
        let app = try findApp(args.string("app_id"))
        let info = data.loadAppDataInfo(for: app)

        let settings: [JSONValue] = (app.settings ?? []).map { setting in
            var entry: [String: JSONValue] = [
                "id": .string(setting.id),
                "name": .string(setting.name ?? setting.id),
                "type": .string(setting.type ?? "text"),
                "value": .string(clip(setting.val.wireText, 500)),
            ]
            if let desc = setting.desc, !desc.isEmpty { entry["desc"] = .string(clip(plainText(desc), 300)) }
            if let items = setting.items, !items.isEmpty {
                entry["options"] = .array(items.prefix(40).map { ["key": .string($0.key), "label": .string($0.label)] })
            }
            return .object(entry)
        }
        var scripts: [JSONValue] = []
        if let main = app.script, !main.isEmpty {
            scripts.append(["index": "main", "name": "主脚本", "url": .string(main)])
        }
        for (index, script) in (app.scripts ?? []).enumerated() {
            scripts.append(["index": .number(Double(index)), "name": .string(script.name), "url": .string(script.script)])
        }
        let keys: [JSONValue] = info.datas.map { item in
            let text = item.val.displayText
            return ["key": .string(item.key), "value": .string(clip(text, 300)), "length": .number(Double(text.count))]
        }
        let sessions: [JSONValue] = info.sessions.map { session in
            [
                "id": .string(session.id),
                "name": .string(session.name),
                "created": .string(session.createTime),
                "is_current": .bool(info.curSession?.id == session.id),
                "keys": .number(Double(session.datas.count)),
            ]
        }
        let description = ([app.desc ?? ""] + (app.descs ?? []) + [app.desc_html ?? ""] + (app.descs_html ?? []))
            .map(plainText).filter { !$0.isEmpty }.joined(separator: "\n")

        return ok([
            "id": .string(app.id),
            "name": .string(app.name),
            "author": .string(app.author),
            "repo": .string(app.repo ?? ""),
            "subscription": .string(subscriptionNamesByApp(data)[app.id] ?? ""),
            "is_favorite": .bool(app.isFav ?? false),
            "description": .string(clip(description, 2000)),
            "settings": .array(settings),
            "scripts": .array(scripts),
            "data_keys": .array(keys),
            "sessions": .array(sessions),
        ])
    }

    private func listSubscriptions() async throws -> AssistantToolOutcome {
        let data = try await freshBoxData()
        let subs: [JSONValue] = data.displayAppSubSummaries.map { sub in
            let cache = data.appSubCaches[sub.url ?? ""]
            return [
                "name": .string(sub.name),
                "url": .string(sub.url ?? ""),
                "author": .string(cache?.author ?? ""),
                "apps": .number(Double(sub.appCount)),
                "updated": .string(sub.updateTime),
                "loaded": .bool(cache?.isValid == true),
                "issues": .number(Double(sub.issueCount)),
            ]
        }
        return ok(["count": .number(Double(subs.count)), "subscriptions": .array(subs)])
    }

    private func readData(_ args: JSONFields) async throws -> AssistantToolOutcome {
        let keys = (args["keys"]?.arrayValue ?? []).compactMap(\.scalarText).filter { !$0.isEmpty }
        guard !keys.isEmpty else { throw ToolError(message: "keys 不能为空") }
        guard keys.count <= 20 else { throw ToolError(message: "一次最多读取 20 个键") }
        var values: [String: JSONValue] = [:]
        for key in keys {
            try checkExecutionTarget()
            do {
                let resp: DataQueryResp = try await NetworkProvider.request(.queryData(key: key))
                if let value = resp.val {
                    let text = value.displayText
                    values[key] = ["value": .string(clip(text, 4000)), "length": .number(Double(text.count))]
                } else {
                    values[key] = ["value": .null, "note": "未设置"]
                }
            } catch {
                values[key] = ["error": .string((error as? LocalizedError)?.errorDescription ?? "读取失败")]
            }
        }
        try checkExecutionTarget()
        return ok(.object(values))
    }

    private func listBackups() async throws -> AssistantToolOutcome {
        let data = try await freshBoxData()
        let backups: [JSONValue] = (data.globalbaks ?? []).map { backup in
            ["id": .string(backup.id), "name": .string(backup.name), "created": .string(backup.createTime ?? "")]
        }
        return ok(["count": .number(Double(backups.count)), "backups": .array(backups)])
    }

    private func fetchURL(_ args: JSONFields) async throws -> AssistantToolOutcome {
        guard let raw = args.trimmedString("url"), let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw ToolError(message: "url 必须是 http 或 https 地址")
        }
        let maxChars = min(max(Int(args.number("max_chars") ?? 20_000), 500), 60_000)
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = try await LLMTransport.collect(bytes, limit: 512 * 1024)
        let text = String(decoding: body.droppingUTF8BOM(), as: UTF8.self)
        return ok([
            "status": .number(Double(status)),
            "content_type": .string((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""),
            "length": .number(Double(text.count)),
            "body": .string(clip(text, maxChars)),
        ])
    }

    // MARK: - Writes

    private func setFavorite(_ args: JSONFields) async throws -> AssistantToolOutcome {
        _ = try await freshBoxData()
        let app = try findApp(args.string("app_id"))
        guard let favorite = args.bool("favorite") else { throw ToolError(message: "缺少 favorite") }
        var ids = boxModel.boxData.usercfgs?.favapps ?? []
        ids.removeAll { $0 == app.id }
        if favorite { ids.append(app.id) }
        try checkExecutionTarget()
        let result = await boxModel.updateDataAsync(path: "usercfgs.favapps", data: ids)
        lastRefresh = nil
        if case .failure(let error) = result { throw ToolError(message: "保存失败：\(error)") }
        let isFavorite = boxModel.boxData.usercfgs?.favapps.contains(app.id) ?? false
        return ok(["app": .string(app.name), "favorite": .bool(favorite)], confirmsSuccess: isFavorite == favorite)
    }

    private func refreshSubscriptions(_ args: JSONFields) async throws -> AssistantToolOutcome {
        let outcome: BoxJsViewModel.SubscriptionRefresh
        if let url = args.trimmedString("url") {
            outcome = await boxModel.reloadAppSub(url: url)
        } else {
            outcome = await boxModel.reloadAllAppSub()
        }
        lastRefresh = Date()
        switch outcome {
        case .refreshed: return ok(["result": "已刷新", "subscriptions": .number(Double(boxModel.cachedAppSubSummaries.count))])
        case .partial: return ok(["result": "部分刷新成功：BoxJS 无法访问其中一些订阅地址"])
        case .failed: throw ToolError(message: "刷新失败")
        }
    }

    private func createBackup(_ args: JSONFields) async throws -> AssistantToolOutcome {
        let before = boxModel.boxData.globalbaks?.count ?? 0
        await boxModel.saveGlobalBak(name: args.trimmedString("name"))
        let after = boxModel.boxData.globalbaks?.count ?? 0
        guard after > before else { throw ToolError(message: "备份未创建") }
        return ok(["result": "已创建备份", "backup_count": .number(Double(after))])
    }

    private func saveData(_ args: JSONFields) async throws -> AssistantToolOutcome {
        let items = args["items"]?.arrayValue ?? []
        guard !items.isEmpty else { throw ToolError(message: "items 不能为空") }
        guard items.count <= 20 else { throw ToolError(message: "一次最多写入 20 个键") }
        let datas: [SessionData] = try items.map { item in
            guard let key = item["key"]?.scalarText, !key.isEmpty else { throw ToolError(message: "每一项都需要 key") }
            return SessionData(key: key, val: .string((item["value"] ?? .string("")).wireText))
        }
        let confirmed = try await write(datas)
        return ok(["saved": .array(datas.map { .string($0.key) })], confirmsSuccess: confirmed)
    }

    private func updateSettings(_ args: JSONFields) async throws -> AssistantToolOutcome {
        _ = try await freshBoxData()
        let app = try findApp(args.string("app_id"))
        guard let values = args["values"]?.objectValue, !values.isEmpty else {
            throw ToolError(message: "values 不能为空")
        }
        let settings = app.settings ?? []
        let known = Set(settings.map(\.id))
        let unknown = values.keys.filter { !known.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw ToolError(message: "「\(app.name)」没有这些设置项：\(unknown.joined(separator: ", "))。可用的 id：\(settings.map(\.id).joined(separator: ", "))")
        }
        let datas = values.keys.sorted().map { SessionData(key: $0, val: .string(values[$0]!.wireText)) }
        let confirmed = try await write(datas)
        return ok(["app": .string(app.name), "updated": .object(Dictionary(uniqueKeysWithValues: datas.map { ($0.key, $0.val) }))],
                  confirmsSuccess: confirmed)
    }

    private func runAppScript(_ args: JSONFields) async throws -> AssistantToolOutcome {
        _ = try await freshBoxData()
        let app = try findApp(args.string("app_id"))
        let scripts = app.scripts ?? []
        let selector = args["script"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let target: (name: String, url: String, timeout: Double?)
        if selector.isEmpty || selector == "main" {
            if let main = app.script, !main.isEmpty {
                target = ("主脚本", main, app.scriptTimeout)
            } else if let first = scripts.first, scripts.count == 1 {
                target = (first.name, first.script, first.timeout)
            } else {
                throw ToolError(message: "「\(app.name)」没有主脚本，请指定 script（可选：\(scripts.map(\.name).joined(separator: "、"))）")
            }
        } else if let index = Int(selector), scripts.indices.contains(index) {
            target = (scripts[index].name, scripts[index].script, scripts[index].timeout)
        } else if let match = scripts.first(where: { $0.name == selector || $0.script == selector }) {
            target = (match.name, match.script, match.timeout)
        } else if selector == app.script {
            target = ("主脚本", selector, app.scriptTimeout)
        } else {
            throw ToolError(message: "找不到脚本「\(selector)」，可选：\(scripts.map(\.name).joined(separator: "、"))")
        }

        try checkExecutionTarget()
        let resp: ScriptResp = try await NetworkProvider.request(.runScript(url: target.url, timeout: target.timeout))
        lastRefresh = nil
        return scriptOutcome(resp, name: target.name)
    }

    private func runScriptCode(_ args: JSONFields) async throws -> AssistantToolOutcome {
        guard let code = args.string("code"), !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError(message: "code 不能为空")
        }
        let env = try await EnvScriptLoader.loadEnvMinScript()
        try checkExecutionTarget()
        let resp: ScriptResp = try await NetworkProvider.request(.runTxtScript(script: code + "\n" + env))
        lastRefresh = nil
        return scriptOutcome(resp, name: "代码")
    }

    private func addSubscription(_ args: JSONFields) async throws -> AssistantToolOutcome {
        guard let url = args.trimmedString("url") else { throw ToolError(message: "缺少 url") }
        if boxModel.boxData.appsubs.contains(where: { $0.url == url }) {
            throw ToolError(message: "该订阅已存在")
        }
        await boxModel.flushPendingDataUpdates()
        try checkExecutionTarget()
        let data = try await ApiRequest.addAppSub(url: url)
        boxModel.boxData = data
        lastRefresh = Date()
        let summary = data.displayAppSubSummaries.first { $0.url == url }
        return ok(["result": "已添加", "name": .string(summary?.name ?? ""), "apps": .number(Double(summary?.appCount ?? 0))])
    }

    private func applySession(_ args: JSONFields) async throws -> AssistantToolOutcome {
        _ = try await freshBoxData()
        let app = try findApp(args.string("app_id"))
        guard let sessionID = args.string("session_id"),
              let session = boxModel.boxData.sessions.first(where: { $0.id == sessionID }) else {
            throw ToolError(message: "找不到该会话")
        }
        guard session.appId == app.id else { throw ToolError(message: "该会话不属于「\(app.name)」") }
        try checkExecutionTarget()
        boxModel.useAppSession(sessionId: session.id, appId: app.id)
        lastRefresh = nil
        return ok(["result": "已应用会话", "app": .string(app.name), "session": .string(session.name),
                   "keys": .number(Double(session.datas.count))], confirmsSuccess: false)
    }

    // MARK: - Helpers

    /// The latest box data. Queued UI writes land first so they are not overwritten.
    private func freshBoxData() async throws -> BoxDataResp {
        if let lastRefresh, refreshedURL == ApiManager.shared.baseURL, Date().timeIntervalSince(lastRefresh) < 5 { return boxModel.boxData }
        await boxModel.flushPendingDataUpdates()
        try checkExecutionTarget()
        if let fresh: BoxDataResp = try? await NetworkProvider.request(.getBoxData) {
            try checkExecutionTarget()
            boxModel.boxData = fresh
            lastRefresh = Date()
        } else if NetworkProvider.expectedBoxURL != nil {
            throw ToolError(message: "无法读取当前 BoxJS 实例的数据。")
        }
        return boxModel.boxData
    }

    private func write(_ datas: [SessionData]) async throws -> Bool {
        await boxModel.flushPendingDataUpdates()
        try checkExecutionTarget()
        do {
            let data: BoxDataResp = try await NetworkProvider.request(.saveData(params: datas))
            boxModel.boxData = data
            lastRefresh = Date()
            return true
        } catch let error as RequestError where error.mayHaveBeenApplied {
            lastRefresh = nil
            return false
        }
    }

    private func findApp(_ id: String?) throws -> AppModel {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            throw ToolError(message: "缺少 app_id")
        }
        let apps = boxModel.cachedApps
        if let app = apps.first(where: { $0.id == id }) ?? apps.first(where: { $0.id.lowercased() == id.lowercased() })
            ?? apps.first(where: { $0.name == id }) {
            return app
        }
        throw ToolError(message: "找不到应用「\(id)」，请先用 search_apps 查找准确的 app_id")
    }

    private func subscriptionNamesByApp(_ data: BoxDataResp) -> [String: String] {
        var names: [String: String] = [:]
        let caches = data.displayAppSubCaches
        for sub in data.appsubs where !(sub.isErr ?? false) {
            guard let cache = caches[sub.url] else { continue }
            for app in cache.apps where names[app.id] == nil { names[app.id] = cache.name }
        }
        for app in data.sysapps where names[app.id] == nil { names[app.id] = "BoxJS 内置" }
        return names
    }

    private func scriptOutcome(_ resp: ScriptResp, name: String) -> AssistantToolOutcome {
        if let exception = resp.exception, !exception.isEmpty {
            return AssistantToolOutcome(output: render(["script": .string(name), "exception": .string(clip(exception, 4000)),
                                                         "output": .string(clip(resp.output ?? "", 8000))]), isError: true)
        }
        return ok(["script": .string(name), "output": .string(clip(resp.output ?? "", 12_000))])
    }

    // MARK: - Files

    private func readAttachment(_ args: JSONFields) throws -> AssistantToolOutcome {
        guard let context = fileContext else { throw ToolError(message: "当前对话没有附件") }
        guard let name = args.trimmedString("name") else { throw ToolError(message: "缺少 name") }
        guard let file = context.attachments.last(where: { $0.name == name })
            ?? context.attachments.last(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            let names = context.attachments.map(\.name)
            throw ToolError(message: names.isEmpty ? "当前对话没有附件" : "没有名为「\(name)」的附件，可用：\(names.joined(separator: "、"))")
        }
        guard file.kind != .image else { throw ToolError(message: "「\(file.name)」是图片，已直接发送给你，无需读取") }
        guard let text = context.store.text(of: file, in: context.conversationID) else {
            throw ToolError(message: "「\(file.name)」的文件已不存在")
        }
        let offset = max(0, Int(args.number("offset") ?? 0))
        let length = min(max(1, Int(args.number("length") ?? 20_000)), 50_000)
        guard offset < text.count || text.isEmpty else {
            throw ToolError(message: "offset 超出范围，附件共 \(text.count) 字符")
        }
        let start = text.index(text.startIndex, offsetBy: offset)
        let end = text.index(start, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        let chunk = String(text[start..<end])
        return AssistantToolOutcome(output: JSONValue.object([
            "name": .string(file.name),
            "total_chars": .number(Double(text.count)),
            "offset": .number(Double(offset)),
            "returned": .number(Double(chunk.count)),
            "has_more": .bool(offset + chunk.count < text.count),
            "content": .string(chunk),
        ]).compactJSONText, isError: false)
    }

    private func exportFile(_ args: JSONFields) async throws -> AssistantToolOutcome {
        guard let context = fileContext else { throw ToolError(message: "无法保存文件") }
        guard var name = args.trimmedString("filename") else { throw ToolError(message: "缺少 filename") }
        let content = args.string("content")
        let keys = (args["data_keys"]?.arrayValue ?? []).compactMap(\.scalarText).filter { !$0.isEmpty }
        let backupID = args.trimmedString("backup_id")
        let sources = [content != nil, !keys.isEmpty, backupID != nil].filter { $0 }.count
        guard sources == 1 else { throw ToolError(message: "content、data_keys、backup_id 必须且只能提供一个") }

        let text: String
        if let content {
            text = content
        } else if !keys.isEmpty {
            guard keys.count <= 50 else { throw ToolError(message: "一次最多导出 50 个数据键") }
            var values: [String: JSONValue] = [:]
            for key in keys {
                try checkExecutionTarget()
                let resp: DataQueryResp = try await NetworkProvider.request(.queryData(key: key))
                values[key] = resp.val.map { .string($0.wireText) } ?? .null
            }
            text = JSONValue.object(values).prettyJSONText
        } else {
            let backup: JSONValue = try await NetworkProvider.request(.loadGlobalBak(id: backupID ?? ""))
            guard backup.objectValue != nil else { throw ToolError(message: "找不到备份 \(backupID ?? "")") }
            text = backup.prettyJSONText
        }

        try checkExecutionTarget()
        if (name as NSString).pathExtension.isEmpty { name += content == nil ? ".json" : ".txt" }
        let file: AssistantFile
        do {
            file = try context.store.save(Data(text.utf8), name: name, kind: .text,
                                          mimeType: AssistantFileStore.mimeType(forTextFile: name),
                                          in: context.conversationID)
        } catch {
            throw ToolError(message: (error as? LocalizedError)?.errorDescription ?? "保存失败")
        }
        var outcome = ok([
            "file": .string(file.name),
            "bytes": .number(Double(file.byteCount)),
            "result": .string("已生成文件，\(AssistantPrompt.fileDestination)"),
        ])
        outcome.file = file
        return outcome
    }

    private func ok(_ value: JSONValue, confirmsSuccess: Bool = true) -> AssistantToolOutcome {
        AssistantToolOutcome(output: render(value), isError: false, confirmsSuccess: confirmsSuccess)
    }

    private func render(_ value: JSONValue) -> String {
        clip(value.compactJSONText, Self.maxOutputCharacters)
    }

    private func clip(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…（已截断，共 \(text.count) 字符）"
    }

    /// Descriptions are often HTML; the model only needs the text.
    private func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, plain) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: plain)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
