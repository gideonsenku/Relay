//
//  AssistantChanges.swift
//  RelayMac
//
//  What a write would change, in the user's terms: "哔哩哔哩 › 失败重试 0 → 2"
//  for settings, "key  旧值 → 新值" for data keys. Read from the call's
//  arguments and the current BoxJS data; the old value is only shown while the
//  call waits (afterwards it is the new one). Also the app page's 动态 line for
//  settings the assistant changed.
//

import Foundation

struct AssistantChange: Identifiable, Equatable {
    let id: String
    let label: String
    let old: String?
    let new: String

    private static let valueLimit = 80

    @MainActor
    static func changes(for call: AssistantToolCall, boxModel: BoxJsViewModel, includeOld: Bool) -> [AssistantChange] {
        guard let args = JSONValue.toolArguments(call.arguments) else { return [] }
        switch call.name {
        case "update_app_settings":
            guard let values = args["values"]?.objectValue, !values.isEmpty else { return [] }
            let appID = args["app_id"]?.scalarText ?? ""
            let app = findApp(appID, in: boxModel)
            return values.keys.sorted().map { key in
                let setting = app?.settings?.first { $0.id == key }
                let label = "\(app?.name ?? appID) › \(setting?.name ?? key)"
                return AssistantChange(
                    id: key,
                    label: label,
                    old: includeOld ? setting.map { display($0.val, items: $0.items) } : nil,
                    new: display(values[key] ?? .string(""), items: setting?.items)
                )
            }
        case "save_data":
            let items = args["items"]?.arrayValue ?? []
            return items.compactMap { item -> AssistantChange? in
                guard let key = item["key"]?.scalarText, !key.isEmpty else { return nil }
                let old = boxModel.boxData.datas[key].map { clip($0.displayText) }
                return AssistantChange(id: key, label: key, old: includeOld ? (old ?? "") : nil,
                                       new: clip((item["value"] ?? .string("")).wireText))
            }
        default:
            return []
        }
    }

    /// The setting ids an `update_app_settings` call changed, with their names.
    @MainActor
    static func settingNames(of call: AssistantToolCall, app: AppModel) -> [String] {
        guard call.name == "update_app_settings", let args = JSONValue.toolArguments(call.arguments),
              let values = args["values"]?.objectValue else { return [] }
        return values.keys.sorted().map { key in app.settings?.first { $0.id == key }?.name ?? key }
    }

    @MainActor
    static func findApp(_ id: String, in boxModel: BoxJsViewModel) -> AppModel? {
        let apps = boxModel.cachedApps
        return apps.first { $0.id == id } ?? apps.first { $0.id.lowercased() == id.lowercased() } ?? apps.first { $0.name == id }
    }

    /// Option keys shown by their labels ("x,y" → "选项X、选项Y").
    private static func display(_ value: JSONValue, items: [RadioItem]?) -> String {
        let text = value.wireText
        guard let items, !items.isEmpty else { return clip(text) }
        let keys = value.arrayValue?.compactMap(\.scalarText) ?? text.split(separator: ",").map(String.init)
        let labels = keys.map { key in items.first { $0.key == key }?.label ?? key }
        return clip(labels.joined(separator: "、"))
    }

    private static func clip(_ text: String) -> String {
        let single = text.replacingOccurrences(of: "\n", with: " ")
        return single.count > valueLimit ? String(single.prefix(valueLimit)) + "…" : single
    }
}

/// Settings of one app the assistant changed, for the app page's 动态.
struct AssistantAppChange: Identifiable {
    let id: String
    let date: Date
    let settings: [String]
    let conversationID: UUID

    @MainActor
    static func changes(to app: AppModel, in history: [AssistantConversation], limit: Int = 5) -> [AssistantAppChange] {
        var out: [AssistantAppChange] = []
        for conversation in history {
            for message in conversation.messages where message.role == .assistant {
                for call in message.toolCalls where call.name == "update_app_settings" && call.status == .succeeded {
                    guard let args = JSONValue.toolArguments(call.arguments),
                          let appID = args["app_id"]?.scalarText,
                          appID == app.id || appID.lowercased() == app.id.lowercased() || appID == app.name
                    else { continue }
                    let names = AssistantChange.settingNames(of: call, app: app)
                    guard !names.isEmpty else { continue }
                    out.append(AssistantAppChange(id: "assistant-\(call.id)", date: message.createdAt,
                                                  settings: names, conversationID: conversation.id))
                }
            }
        }
        return Array(out.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// "AI 助手修改了「通知方式」" (board 应用页 › 动态).
    var title: String {
        let shown = settings.prefix(2).map { "「\($0)」" }.joined(separator: "")
        return "AI 助手修改了\(shown)\(settings.count > 2 ? " 等 \(settings.count) 项" : "")"
    }
}
