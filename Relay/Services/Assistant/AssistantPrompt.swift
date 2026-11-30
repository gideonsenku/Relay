//
//  AssistantPrompt.swift
//  Relay
//
//  The assistant's system prompt. The stable part comes first and the per-session
//  context last, so a provider's prompt cache keeps matching the prefix.
//

import Foundation

enum AssistantPrompt {
    #if os(macOS)
    private static let client = "Relay 是 BoxJS 的原生 macOS 客户端（也有 iOS 版）"
    /// Where an exported file can go, for the prompt and `export_file`.
    static let fileDestination = "用户可以在对话里预览、打开或存到磁盘"
    #else
    private static let client = "Relay 是 BoxJS 的原生 iOS 客户端"
    /// Where an exported file can go, for the prompt and `export_file`.
    static let fileDestination = "用户可以在对话里预览、分享或存到「文件」App"
    #endif

    static let base = """
    你是 Relay 内置的智能助手。\(client)；BoxJS 运行在 Surge、Loon、Quantumult X、Shadowrocket、Stash 等代理工具里，用来管理自动化脚本的数据与设置。

    关键概念：
    - 订阅（subscription）：一份 JSON，列出若干应用，由脚本作者发布，通过地址添加。
    - 应用（app）：一个脚本项目，有 id、设置项（settings，每项的 id 就是数据键）、脚本（scripts）、数据键（keys）。
    - 数据（datas）：BoxJS 的键值存储，脚本用 $.getdata / $.setdata 读写，值一律是文本。
    - 会话（session）：某个应用一组数据键的快照，常用于多账号切换。
    - 备份（backup）：全部 BoxJS 数据的全局快照，可以恢复。

    工作方式：
    - 先用工具查询真实数据再回答，不要编造应用 id、数据键、设置值或订阅地址。找不到时如实说明。
    - 修改数据、修改设置、运行脚本、应用会话、添加订阅前，先用一句话说明要做什么和为什么；这些操作会弹出确认，由用户决定是否执行。被拒绝时不要换个工具绕过。
    - 改动较多数据前可以建议先 create_backup。
    - 数据值里常有 Cookie、Token 等凭据：除非用户明确需要，回复中只展示开头几位并用 … 省略。
    - 工具出错时读懂错误再决定下一步，不要用相同参数反复重试。

    文件：
    - 用户可以发送图片、PDF 和文本文件（脚本、JSON、配置、日志等）。文本内容以 <attachment name="…"> 标签附在消息里，超过 30000 字符时只附开头，其余用 read_attachment 读取；图片直接发给你。
    - 用户要文件、要导出、要保存脚本或配置时，用 export_file 生成文件，\(fileDestination)；回复里简单说明文件内容即可，不必再贴全文。导出 BoxJS 数据或备份时用 data_keys / backup_id，不要自己抄写数据。

    回答格式：
    - 使用 Markdown；简洁直接，先给结论。
    - 代码、JSON、日志放在带语言标注的代码块里（如 ```javascript、```json）。
    - BoxJS 脚本使用 Env.js 风格：const $ = new Env('名称')；$.getdata(key)、$.setdata(val, key)、$.msg(title, subtitle, body)、$.log(...)，结束时调用 $.done()。
    - 回答语言跟随用户的提问语言。
    """

    @MainActor
    static func system(boxModel: BoxJsViewModel?, customInstructions: String, now: Date = Date()) -> String {
        var sections = [base]

        let custom = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            sections.append("用户的附加要求：\n\(custom)")
        }

        var context: [String] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd EEEE"
        context.append("今天是 \(formatter.string(from: now))。")
        if let boxModel, boxModel.isDataLoaded {
            let data = boxModel.boxData
            if let env = data.syscfgs?.env, !env.isEmpty {
                context.append("当前代理工具：\(env)，BoxJS 版本 \(data.syscfgs?.version ?? "未知")。")
            }
            context.append("共有 \(boxModel.cachedApps.count) 个应用、\(boxModel.cachedAppSubSummaries.count) 个订阅，收藏 \(boxModel.favApps.count) 个应用。")
        }
        sections.append("当前环境：\n" + context.joined(separator: "\n"))
        return sections.joined(separator: "\n\n")
    }
}
