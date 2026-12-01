//
//  AssistantPage.swift
//  RelayMac
//
//  前往 › AI 助手 (⌘3, 方向 D): saved conversations in a column on the left
//  (newest first, grouped by day), the transcript and the composer on the
//  right under a header row with the model. With no model configured the page
//  leads to Settings › AI 助手. Files can be dropped anywhere on the conversation.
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
                    .frame(width: 248)
                    .overlay(alignment: .trailing) { RColor.line2.frame(width: 1) }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                header
                conversation
            }
        }
        .focusedSceneValue(\.assistantComposer, AssistantComposerContext(attachFiles: { [assistant, toastManager] in
            AssistantActions.chooseFiles(for: assistant, toast: toastManager)
        }))
        .onAppear { pageState.focusComposer() }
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
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.accentText)
                Text("有什么可以帮你？")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(RColor.text)
                Text("我可以查看和修改 BoxJS 的应用、订阅、数据与会话，运行脚本，或帮你写脚本。修改数据和运行脚本前会先问你。")
                    .font(RFont.body)
                    .foregroundStyle(RColor.text2)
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
                                .foregroundStyle(RColor.text)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .font(RFont.body)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(SuggestionButtonStyle())
                    .disabled(!chrome.status.canSend)
                }
            }
        }
    }

    private var setupPrompt: some View {
        REmptyState(systemImage: "sparkles", title: "配置 AI 助手",
                    message: "填写模型服务的地址、API Key 和模型，选 OpenAI 或 Anthropic 协议。之后助手就能查看和修改 BoxJS 的应用、数据与会话，运行脚本，或帮你写脚本。") {
            Button("打开 AI 助手设置…", action: showSettings)
                .buttonStyle(.rPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { showsHistory.toggle() }
            } label: {
                Label(showsHistory ? "隐藏历史对话" : "显示历史对话", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.rIcon)
            .help(showsHistory ? "隐藏历史对话" : "显示历史对话")

            Text(chrome.status.hasMessages ? chrome.status.title : "新对话")
                .font(RFont.pageTitle)
                .foregroundStyle(RColor.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)

            Button(action: showSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                    Text(settings.isConfigured ? modelText : "配置模型")
                        .lineLimit(1)
                }
            }
            .buttonStyle(.rGhost)
            .help("在 设置 › AI 助手 里更换模型、协议或工具权限")

            Button {
                AssistantConversationExport.save(assistant.conversation, toast: toastManager)
            } label: {
                Label("导出对话", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.rIcon)
            .help("把这个对话导出为 Markdown")
            .disabled(!chrome.status.hasMessages)

            Button {
                assistant.newConversation()
                pageState.focusComposer()
            } label: {
                Label("新对话", systemImage: "square.and.pencil")
            }
            .buttonStyle(.rIcon)
            .help("新对话")
            .disabled(chrome.status.isRunning || !chrome.status.hasMessages)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: 52)
        .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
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
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("AI 助手")
                    .font(RFont.pageTitle)
                    .foregroundStyle(RColor.text)
                if !chrome.history.isEmpty {
                    Text("\(chrome.history.count)")
                        .font(RFont.small)
                        .foregroundStyle(RColor.text2)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
                Menu {
                    Button("清空全部历史对话…", role: .destructive) { confirmClear = true }
                        .disabled(chrome.status.isRunning || chrome.history.isEmpty)
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(.rIcon)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .frame(height: 52)
            .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }

            if chrome.history.isEmpty {
                Text("还没有历史对话")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(sections, id: \.title) { section in
                    RCaption(section.title)
                        .padding(.horizontal, 10)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                    ForEach(section.items) { item in
                        HistoryRow(item: item, selected: item.id == chrome.currentID) {
                            if item.id != chrome.currentID { assistant.open(item.id) }
                            focused = true
                        }
                        .contextMenu {
                            Button("导出为 Markdown…") { AssistantConversationExport.save(item, toast: toastManager) }
                            Divider()
                            Button("删除…", role: .destructive) { deleteTarget = item }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onDeleteCommand {
            if let item = conversation(chrome.currentID) { deleteTarget = item }
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            let ids = chrome.history.map(\.id)
            guard !ids.isEmpty, !chrome.status.isRunning else { return .handled }
            let current = chrome.currentID.flatMap { ids.firstIndex(of: $0) }
            let step = press.key == .downArrow ? 1 : -1
            let next = current.map { min(max($0 + step, 0), ids.count - 1) } ?? 0
            if ids[next] != chrome.currentID { assistant.open(ids[next]) }
            return .handled
        }
    }

    private func conversation(_ id: UUID?) -> AssistantConversation? {
        guard let id else { return nil }
        return chrome.history.first { $0.id == id }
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

    static func preview(_ item: AssistantConversation) -> String {
        let answer = item.messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text
        let text = answer ?? item.messages.first?.text ?? ""
        return text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.relayClock : date.relayDay
    }
}

/// A saved conversation: its title, then the last answer and when.
private struct HistoryRow: View {
    let item: AssistantConversation
    let selected: Bool
    let tap: () -> Void

    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(RFont.bodyMedium)
                .foregroundStyle(RColor.text)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(AssistantHistoryList.preview(item))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(AssistantHistoryList.time(item.updatedAt))
                    .monospacedDigit()
                    .layoutPriority(1)
            }
            .font(RFont.caption)
            .foregroundStyle(RColor.text2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? RSelectionTint.fill(palette, dark: colorScheme == .dark) : (hovering ? RColor.hover : .clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .onHover { hovering = $0 }
        .help(item.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "打开", tap)
    }
}

/// A welcome suggestion: a hairline card that warms on hover.
private struct SuggestionButtonStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? RColor.press : (hovering ? RColor.hover : RColor.panel),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.5)
            .onHover { hovering = $0 }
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
