//
//  AssistantPage.swift
//  RelayMac
//
//  前往 › AI 助手 (⌘4): saved conversations in a column on the left (newest
//  first, grouped by day), the transcript and the composer on the right. With
//  no model configured the page leads to Settings › AI 助手. Files can be
//  dropped anywhere on the conversation.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// What the page's chrome (title, toolbar, history column) shows. The view
/// model publishes on every streamed token; the chrome only needs to change
/// when one of these does, so it watches this instead of the view model.
@MainActor
final class AssistantChrome: ObservableObject {
    struct Status: Equatable {
        var title = ""
        var hasMessages = false
        var isRunning = false
        var canSend = true
    }

    @Published private(set) var status = Status()
    @Published private(set) var history: [AssistantConversation] = []
    @Published private(set) var currentID: UUID?

    private var cancellables = Set<AnyCancellable>()

    init(_ assistant: AssistantViewModel) {
        status = Self.status(of: assistant)
        history = assistant.history
        currentID = assistant.conversation.id
        // `objectWillChange` fires before the change lands; read it on the next turn.
        assistant.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { [unowned assistant] _ in Self.status(of: assistant) }
            .removeDuplicates()
            .sink { [weak self] in self?.status = $0 }
            .store(in: &cancellables)
        assistant.$history
            .sink { [weak self] in self?.history = $0 }
            .store(in: &cancellables)
        assistant.$conversation
            .map(\.id)
            .removeDuplicates()
            .sink { [weak self] in self?.currentID = $0 }
            .store(in: &cancellables)
    }

    private static func status(of assistant: AssistantViewModel) -> Status {
        Status(title: assistant.conversation.title, hasMessages: !assistant.conversation.messages.isEmpty,
               isRunning: assistant.isRunning, canSend: assistant.canSend)
    }
}

struct AssistantPage: View {
    // Not observed here: the transcript and the composer observe the view
    // model and the draft themselves, so a token or a keystroke redraws them
    // and not the toolbar and the history column.
    private let assistant = AppServices.shared.assistant
    private var pageState: AssistantPageState { AppServices.shared.assistantPage }
    @StateObject private var chrome = AssistantChrome(AppServices.shared.assistant)
    @ObservedObject private var settings = AssistantSettings.shared
    @EnvironmentObject private var toastManager: ToastManager
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accentPalette) private var palette
    @AppStorage("assistant.showsHistory") private var showsHistory = true
    @State private var dropTargeted = false

    private static let suggestions: [(icon: String, text: String)] = [
        ("star", "我收藏了哪些应用？分别是做什么的？"),
        ("checkmark.shield", "检查一下我的订阅有没有异常"),
        ("info.circle", "当前用的是什么代理工具和 BoxJS 版本？"),
        ("chevron.left.forwardslash.chevron.right", "写一个 BoxJS 脚本：读取 boxjs_host 并发送通知"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            if showsHistory {
                AssistantHistoryList(assistant: assistant, chrome: chrome)
                    .frame(width: 240)
                Divider()
            }
            conversation
        }
        .navigationTitle("AI 助手")
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .focusedSceneValue(\.assistantComposer, AssistantComposerContext(attachFiles: { [assistant, toastManager] in
            AssistantActions.chooseFiles(for: assistant, toast: toastManager)
        }))
        .onAppear { pageState.focusComposer() }
    }

    private var subtitle: String {
        if chrome.status.hasMessages { return chrome.status.title }
        return settings.isConfigured ? modelText : "未配置模型"
    }

    private var modelText: String {
        let model = settings.config.profile(settings.config.style.profileKind).model
        return model.isEmpty ? "未选择模型" : "\(model) · \(settings.config.style.shortTitle)"
    }

    // MARK: Conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            if settings.isConfigured || chrome.status.hasMessages {
                AssistantTranscript(assistant: assistant) { welcome }
            } else {
                setupPrompt
            }
            PageComposer(assistant: assistant, pageState: pageState, send: send)
            .frame(maxWidth: 780)
            .padding(.horizontal, 28)
            .padding(.top, 6)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            AssistantActions.attach(providers, to: assistant, toast: toastManager)
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.fill, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(palette.soft.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        Label("松手添加到这条消息", systemImage: "paperclip")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.softText)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.accentText)
                Text("有什么可以帮你？")
                    .font(.system(size: 20, weight: .bold))
                Text("我可以查看和修改 BoxJS 的应用、订阅、数据与会话，运行脚本，或帮你写脚本。修改数据和运行脚本前会先问你。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 28)

            VStack(spacing: 8) {
                ForEach(Self.suggestions, id: \.text) { suggestion in
                    Button {
                        send(suggestion.text)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: suggestion.icon)
                                .foregroundStyle(.accentText)
                                .frame(width: 20)
                            Text(suggestion.text)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!chrome.status.canSend)
                }
            }
        }
    }

    private var setupPrompt: some View {
        ContentUnavailableView {
            Label("配置 AI 助手", systemImage: "sparkles")
        } description: {
            Text("填写模型服务的地址、API Key 和模型，选 OpenAI 或 Anthropic 协议。之后助手就能查看和修改 BoxJS 的应用、数据与会话，运行脚本，或帮你写脚本。")
        } actions: {
            Button("打开 AI 助手设置…", action: showSettings)
                .prominentAccentButton()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showsHistory.toggle() }
            } label: {
                Label(showsHistory ? "隐藏历史对话" : "显示历史对话", systemImage: "clock.arrow.circlepath")
            }
            .help(showsHistory ? "隐藏历史对话" : "显示历史对话")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button(action: showSettings) {
                Label(settings.isConfigured ? modelText : "配置模型", systemImage: "cpu")
                    .labelStyle(.titleAndIcon)
            }
            .help("在 设置 › AI 助手 里更换模型、协议或工具权限")

            Button {
                AssistantConversationExport.save(assistant.conversation, toast: toastManager)
            } label: {
                Label("导出对话", systemImage: "square.and.arrow.up")
            }
            .help("把这个对话导出为 Markdown")
            .disabled(!chrome.status.hasMessages)

            Button {
                assistant.newConversation()
                pageState.focusComposer()
            } label: {
                Label("新对话", systemImage: "square.and.pencil")
            }
            .help("新对话")
            .disabled(chrome.status.isRunning || !chrome.status.hasMessages)
        }
    }

    // MARK: Actions

    private func send(_ text: String) {
        guard settings.isConfigured else {
            toastManager.showToast(message: "先在设置里配置模型")
            showSettings()
            return
        }
        guard assistant.canSend else { return }
        assistant.send(text)
        pageState.draft = ""
    }

    private func showSettings() {
        UserDefaults.standard.set(SettingsPane.assistant.rawValue, forKey: SettingsPane.storageKey)
        openSettings()
    }
}

/// The page's composer; observes the draft so typing redraws only this.
private struct PageComposer: View {
    let assistant: AssistantViewModel
    @ObservedObject var pageState: AssistantPageState
    let send: (String) -> Void

    var body: some View {
        AssistantComposer(
            assistant: assistant,
            text: $pageState.draft,
            focusToken: pageState.focusToken,
            send: send
        )
    }
}

// MARK: - History

/// Saved conversations: click to open, ⌫ or the context menu to delete.
private struct AssistantHistoryList: View {
    let assistant: AssistantViewModel
    @ObservedObject var chrome: AssistantChrome
    @EnvironmentObject private var toastManager: ToastManager
    @State private var deleteTarget: AssistantConversation?
    @State private var confirmClear = false

    var body: some View {
        Group {
            if chrome.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("还没有历史对话")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .confirmationDialog(
            "删除对话「\(deleteTarget?.title ?? "")」？",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { item in
            Button("删除", role: .destructive) { assistant.delete(item.id) }
        } message: { _ in
            Text("对话和其中的文件都会删除，无法恢复。")
        }
        .confirmationDialog("清空全部历史对话？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { assistant.deleteAll() }
        } message: {
            Text("\(chrome.history.count) 个对话和其中的文件都会删除，无法恢复。")
        }
    }

    private var list: some View {
        List(selection: selection) {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        row(item)
                            .tag(item.id)
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accentTableSelection()
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let item = conversation(ids.first) {
                Button("导出为 Markdown…") { AssistantConversationExport.save(item, toast: toastManager) }
                Divider()
                Button("删除…", role: .destructive) { deleteTarget = item }
            }
        }
        .onDeleteCommand {
            if let item = conversation(chrome.currentID) { deleteTarget = item }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("\(chrome.history.count) 个对话")
                    .monospacedDigit()
                Spacer()
                Button("清空…") { confirmClear = true }
                    .buttonStyle(.link)
                    .foregroundStyle(.secondary)
                    .disabled(chrome.status.isRunning)
                    .help("删除全部历史对话")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .frame(height: 30)
        }
    }

    private var selection: Binding<UUID?> {
        Binding(
            get: { chrome.history.contains { $0.id == chrome.currentID } ? chrome.currentID : nil },
            set: { id in
                if let id, id != chrome.currentID { assistant.open(id) }
            }
        )
    }

    private func conversation(_ id: UUID?) -> AssistantConversation? {
        guard let id else { return nil }
        return chrome.history.first { $0.id == id }
    }

    private func row(_ item: AssistantConversation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(Self.preview(item))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Self.time(item.updatedAt))
                    .monospacedDigit()
                    .layoutPriority(1)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .onAccentSelection()
        .help(item.title)
    }

    private struct DaySection {
        let title: String
        let items: [AssistantConversation]
    }

    /// 今天 / 昨天 / 过去 7 天 / 更早, like Notes.
    private var sections: [DaySection] {
        let calendar = Calendar.current
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: Date())) ?? .distantPast
        var buckets: [(String, [AssistantConversation])] = [("今天", []), ("昨天", []), ("过去 7 天", []), ("更早", [])]
        for item in chrome.history {
            let index: Int
            if calendar.isDateInToday(item.updatedAt) { index = 0 }
            else if calendar.isDateInYesterday(item.updatedAt) { index = 1 }
            else if item.updatedAt >= weekAgo { index = 2 }
            else { index = 3 }
            buckets[index].1.append(item)
        }
        return buckets.filter { !$0.1.isEmpty }.map { DaySection(title: $0.0, items: $0.1) }
    }

    private static func preview(_ item: AssistantConversation) -> String {
        let answer = item.messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text
        let text = answer ?? item.messages.first?.text ?? ""
        return text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.relayClock : date.relayDay
    }
}

// MARK: - Export

@MainActor
enum AssistantConversationExport {
    static func save(_ conversation: AssistantConversation, toast: ToastManager) {
        let text = conversation.markdown(toolTitle: { AssistantToolbox.info(for: $0).title })
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(conversation.title.replacingOccurrences(of: "/", with: "-")).md"
        panel.canCreateDirectories = true
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
                toast.showToast(message: "已导出「\(url.lastPathComponent)」")
            } catch {
                toast.showToast(message: "导出失败：\(error.localizedDescription)")
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }
}
