//
//  AssistantRunPanel.swift
//  RelayMac
//
//  运行详情 › AI 助手 (⌘J; design board "运行详情"): the assistant beside a run's
//  log. Each run gets its own conversation; its first message carries the run
//  (result, exception, the app's recent runs and the whole log) as an attached
//  text file, so the user sees exactly what the model was given. The panel
//  drives the same view model as the AI 助手 page.
//

import AppKit
import SwiftUI

struct AssistantRunPanel: View {
    let record: RunRecord
    let output: RunOutput
    let app: AppModel?

    @ObservedObject private var assistant = AppServices.shared.assistant
    @ObservedObject private var settings = AssistantSettings.shared
    @ObservedObject private var pageState = AppServices.shared.assistantPage
    @ObservedObject private var runs = RunHistory.shared
    @EnvironmentObject private var toastManager: ToastManager
    @EnvironmentObject private var nav: MacNavigator
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accentPalette) private var palette
    @State private var draft = ""
    @State private var focusToken = 0
    @State private var dropTargeted = false

    /// The view model shows this run's conversation (or the empty one opened for it).
    private var showsRun: Bool {
        let links = RunConversations.shared
        let shown = assistant.conversation.id
        return links.linked(record.id) == shown
            || (links.fresh(record.id) == shown && assistant.conversation.messages.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxHeight: .infinity)
            if settings.isConfigured {
                AssistantComposer(
                    assistant: assistant,
                    text: $draft,
                    placeholder: assistant.conversation.messages.isEmpty || !showsRun ? "问问这次运行，或让它直接去做…" : "继续问，或让它直接去做…",
                    focusToken: focusToken,
                    compact: true,
                    send: send
                )
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .disabled(!showsRun && assistant.isRunning)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            guard showsRun else { return false }
            AssistantActions.attach(providers, to: assistant, toast: toastManager)
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.fill, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .task(id: record.id) { adopt() }
        .onChange(of: assistant.isRunning) { _, running in
            if !running { adopt() }
        }
        .focusedSceneValue(\.assistantComposer, settings.isConfigured ? AssistantComposerContext(attachFiles: { [assistant, toastManager] in
            AssistantActions.chooseFiles(for: assistant, toast: toastManager)
        }) : nil)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.accentText)
            Text("AI 助手")
                .font(.system(size: 13, weight: .semibold))
            Text("这次运行")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.softText)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(palette.soft, in: Capsule())
            Spacer(minLength: 4)
            if showsRun, !assistant.conversation.messages.isEmpty {
                Button {
                    nav.go(.assistant)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("在 AI 助手页面里继续")
            }
            Button {
                pageState.runPanelShown = false
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("关闭 (⌘J)")
            .accessibilityLabel("关闭 AI 助手")
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: 44)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if !settings.isConfigured {
            // Scrolled, so the wrapped text never sets the window's minimum height.
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("先配置模型")
                        .font(.system(size: 13, weight: .semibold))
                    Text("在 设置 › AI 助手 里填写模型服务的地址、API Key 和模型，就能在这里问这次运行为什么失败，或让助手直接改设置、重新运行。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("打开 AI 助手设置…", action: showSettings)
                        .prominentAccentButton()
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if !showsRun && !assistant.isRunning {
            // This run's conversation is being opened.
            Color.clear
        } else if !showsRun {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label("AI 助手正在另一个对话里回答", systemImage: "ellipsis.bubble")
                        .font(.system(size: 13, weight: .semibold))
                    Text("「\(assistant.conversation.title)」还没结束。等它答完，这里会换成这次运行的对话。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("前往") { nav.go(.assistant) }
                        Button("停止", action: assistant.stop)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            AssistantTranscript(assistant: assistant, compact: true) { empty }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(record.failed ? "这次运行失败了，可以问问原因" : "问问这次运行")
                .font(.system(size: 13, weight: .semibold))
            Text("第一条消息会带上这次运行的结果、日志和「\(record.appName)」最近几次的记录。助手还能查看应用设置；改设置、重新运行前会先问你。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            AssistantFlowLayout(spacing: 6) {
                ForEach(suggestions, id: \.self) { text in
                    Button(text) { send(text) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!assistant.canSend)
                }
            }
        }
        .padding(.top, 8)
    }

    private var suggestions: [String] {
        if record.isRunning { return ["这个脚本在做什么？"] }
        if record.failed { return ["为什么失败了？", "怎么避免下次再失败？", "要重新获取 Cookie 吗？"] }
        return ["这次运行做了什么？", "通知里的结果是什么意思？"]
    }

    // MARK: Actions

    /// Shows this run's conversation: the one it already has, else a new empty one.
    /// Waits while the assistant is answering elsewhere.
    private func adopt() {
        guard !assistant.isRunning else { return }
        let links = RunConversations.shared
        if let id = links.linked(record.id), assistant.history.contains(where: { $0.id == id }) {
            if id != assistant.conversation.id { assistant.open(id) }
            return
        }
        guard !showsRun else { return }
        if !assistant.conversation.messages.isEmpty { assistant.newConversation() }
        links.markFresh(assistant.conversation.id, for: record.id)
    }

    private func send(_ text: String) {
        guard settings.isConfigured else {
            showSettings()
            return
        }
        if !showsRun { adopt() }
        guard showsRun, assistant.canSend else { return }
        let first = assistant.conversation.messages.isEmpty
        if first {
            let history = runs.recentRuns(endingWith: record)
            assistant.attachText(AssistantRunContext.text(record: record, output: output, app: app, history: history),
                                 name: AssistantRunContext.fileName(record))
        }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        assistant.send(text, title: first ? "\(record.appName) · \(question)" : nil)
        if first { RunConversations.shared.link(assistant.conversation.id, to: record.id) }
        draft = ""
    }

    private func showSettings() {
        UserDefaults.standard.set(SettingsPane.assistant.rawValue, forKey: SettingsPane.storageKey)
        openSettings()
    }
}

// MARK: - The run, as the model reads it

enum AssistantRunContext {
    static func fileName(_ record: RunRecord) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: record.startedAt)
        let stamp = String(format: "%02d%02d-%02d%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        return "运行记录 \(record.appName) \(stamp).txt"
    }

    static func text(record: RunRecord, output: RunOutput, app: AppModel?, history: [RunRecord]) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "zh_CN")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines = ["这是 Relay 记下的一次脚本运行（Relay 通过 BoxJS 的 /api/runScript 运行），用户正在 Relay for Mac 的运行详情里看它。"]
        if let appID = record.appId {
            lines.append("应用：\(record.appName)（app_id: \(appID)）" + (app == nil ? "，订阅里已经找不到这个应用" : ""))
        }
        lines.append("脚本：\(record.scriptName) — \(record.scriptURL)")
        lines.append("开始：\(stamp.string(from: record.startedAt)) · 用时 \(record.durationText) · 触发：\(record.trigger.label)")
        var context: [String] = []
        if let session = record.session { context.append("会话：\(session)") }
        if let env = record.env { context.append("代理工具：\(env)") }
        if !context.isEmpty { lines.append(context.joined(separator: " · ")) }
        lines.append("结果：\(record.resultText)")
        if let exception = record.exception?.trimmingCharacters(in: .whitespacesAndNewlines), !exception.isEmpty {
            lines.append("异常：\(exception)")
        }
        if let notification = output.notification {
            lines.append("脚本发出的通知：\(notification)")
        }
        let earlier = history.filter { $0.id != record.id }
        if !earlier.isEmpty {
            lines.append("")
            lines.append("这个应用在 Relay 里最近的运行（从旧到新）：")
            for run in earlier {
                var line = "- \(run.relativeTime) \(run.resultText) \(run.durationText)"
                if run.failed, let summary = run.failureSummary { line += "：\(summary)" }
                lines.append(line)
            }
        }
        lines.append("")
        let log = (record.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if log.isEmpty {
            lines.append("运行日志：脚本没有输出。")
        } else {
            lines.append("运行日志（\(output.lineCount) 行）：")
            lines.append(log)
        }
        return lines.joined(separator: "\n")
    }
}
