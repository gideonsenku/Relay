//
//  AssistantView.swift
//  Relay
//
//  The assistant tab: chat transcript, input bar, and entry points to settings and
//  history.
//

import SwiftUI
import UniformTypeIdentifiers

struct AssistantView: View {
    @ObservedObject var assistant: AssistantViewModel
    @ObservedObject private var settings = AssistantSettings.shared
    @EnvironmentObject private var toastManager: ToastManager

    @State private var input = ""
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var isAtBottom = true
    @FocusState private var inputFocused: Bool

    private static let suggestions: [(icon: String, text: String)] = [
        ("star", "我收藏了哪些应用？分别是做什么的？"),
        ("checkmark.shield", "检查一下我的订阅有没有异常"),
        ("info.circle", "当前用的是什么代理工具和 BoxJS 版本？"),
        ("chevron.left.forwardslash.chevron.right", "写一个 BoxJS 脚本：读取 boxjs_host 并发送通知"),
    ]

    var body: some View {
        neboxTabRootNavigationContainer {
            ZStack(alignment: .top) {
                RelayPageBackground()
                if settings.isConfigured || !assistant.conversation.messages.isEmpty {
                    chat
                } else {
                    setupPrompt
                }
            }
            .navigationTitle(assistant.conversation.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 16, weight: .medium))
                    }
                    .accessibilityLabel("历史对话")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        inputFocused = false
                        assistant.newConversation()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 16, weight: .medium))
                    }
                    .disabled(assistant.isRunning || assistant.conversation.messages.isEmpty)
                    .accessibilityLabel("新对话")
                }
            }
            .sheet(isPresented: $showSettings) {
                AssistantSettingsView()
            }
            .sheet(isPresented: $showHistory) {
                AssistantHistoryView(assistant: assistant)
            }
        }
        .neboxLiquidGlassTabBarChrome()
    }

    // MARK: - Chat

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if assistant.conversation.messages.isEmpty && assistant.active == nil {
                        welcome
                    }
                    ForEach(assistant.conversation.messages) { message in
                        AssistantMessageRow(
                            message: message,
                            canRetry: assistant.canRetry && message.id == assistant.conversation.messages.last?.id,
                            actions: rowActions
                        )
                        .equatable()
                        .id(message.id)
                    }
                    if let active = assistant.active {
                        if !active.blocks.isEmpty || active.note != nil {
                            AssistantMessageRow(message: active, isStreaming: true, actions: rowActions)
                                .id("active")
                        }
                    }
                    if assistant.phase != .idle && assistant.phase != .streaming {
                        AssistantActivityView(phase: assistant.phase)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                        .onAppear { isAtBottom = true }
                        .onDisappear { isAtBottom = false }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
            }
            .relaySoftScrollEdge()
            .modifier(InteractiveKeyboardDismiss())
            .onChange(of: assistant.active) { _ in
                guard isAtBottom else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: assistant.conversation.messages.count) { _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: assistant.conversation.id) { _ in
                DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isAtBottom && !assistant.conversation.messages.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.textPrimary)
                            .frame(width: 36, height: 36)
                            .glassTabBar(cornerRadius: 18)
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 8)
                    .transition(.opacity)
                }
            }
            .safeAreaInset(edge: .bottom) {
                inputBar
            }
        }
    }

    private var rowActions: AssistantRowActions {
        AssistantRowActions(
            resolve: { id, decision in
                assistant.resolveApproval(id, decision)
                if decision == .always {
                    toastManager.showToast(message: "已设为总是允许，可在 AI 设置的「工具权限」中修改")
                }
            },
            retry: { assistant.retry() },
            summary: { assistant.approvalSummary(for: $0) },
            fileURL: { assistant.fileURL(for: $0) }
        )
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundColor(.accent)
                Text("有什么可以帮你？")
                    .font(.system(size: 22, weight: .bold))
                    .relayWallpaperAwareForeground(.textPrimary)
                Text("我可以查看和修改 BoxJS 的应用、订阅、数据与会话，运行脚本，或帮你写脚本。修改数据和运行脚本前会先征得你的同意。")
                    .font(.system(size: 14))
                    .relayWallpaperAwareForeground(.textSecondary, secondary: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 24)

            VStack(spacing: 8) {
                ForEach(Self.suggestions, id: \.text) { suggestion in
                    Button {
                        send(suggestion.text)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: suggestion.icon)
                                .font(.system(size: 14))
                                .foregroundColor(.accent)
                                .frame(width: 22)
                            Text(suggestion.text)
                                .font(.system(size: 14))
                                .foregroundColor(.textPrimary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.bgCard))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Input

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { showSettings = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cpu")
                    Text(settings.config.profile(settings.config.style.profileKind).model.nilIfEmpty ?? "未选择模型")
                        .lineLimit(1)
                    Text("· \(settings.config.style.shortTitle)")
                        .foregroundColor(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .glassTabBar(cornerRadius: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("助手设置")

            VStack(alignment: .leading, spacing: 0) {
                if !assistant.pendingAttachments.isEmpty || assistant.importingAttachments > 0 {
                    AssistantPendingAttachmentsBar(
                        files: assistant.pendingAttachments,
                        importing: assistant.importingAttachments,
                        url: { assistant.fileURL(for: $0) },
                        remove: { assistant.removePendingAttachment($0) }
                    )
                }
                inputRow
            }
            .padding(.leading, 6)
            .padding(.trailing, 5)
            .padding(.vertical, 4)
            .glassTabBar(cornerRadius: 22)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .sheet(isPresented: $showPhotoPicker) {
            AssistantPhotoPicker(limit: attachmentRoom) { providers in
                showPhotoPicker = false
                guard !providers.isEmpty else { return }
                Task { report(await assistant.attachImages(providers)) }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { report(await assistant.attachFiles(urls)) }
            case .failure(let error):
                toastManager.showToast(message: error.localizedDescription)
            }
        }
    }

    private var attachmentRoom: Int {
        AssistantViewModel.maxAttachments - assistant.pendingAttachments.count - assistant.importingAttachments
    }

    private func report(_ errors: [String]) {
        guard !errors.isEmpty else { return }
        toastManager.showToast(message: errors.joined(separator: "\n"), duration: 3)
    }

    private var attachMenu: some View {
        Menu {
            Button {
                showPhotoPicker = true
            } label: {
                Label("照片", systemImage: "photo.on.rectangle")
            }
            Button {
                showFileImporter = true
            } label: {
                Label("文件", systemImage: "folder")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.textPrimary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.primary.opacity(0.06)))
        }
        .disabled(attachmentRoom <= 0 || assistant.isRunning)
        .accessibilityLabel("添加附件")
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            attachMenu

            textField
                .font(.system(size: 16))
                .focused($inputFocused)
                .accessibilityIdentifier("assistant.input")
                .padding(.vertical, 9)

            if assistant.isRunning || assistant.hasPendingResponse {
                Button(action: assistant.stop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(UIColor.systemBackground))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.textPrimary))
                }
                .accessibilityLabel("停止")
            } else {
                Button { send(input) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.onAccent)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(canSend ? Color.accent : Color.textInactive))
                }
                .disabled(!canSend)
                .accessibilityLabel("发送")
            }
        }
    }

    @ViewBuilder
    private var textField: some View {
        if #available(iOS 16.0, *) {
            TextField("问问 BoxJS 的任何事…", text: $input, axis: .vertical)
                .lineLimit(1...6)
        } else {
            TextField("问问 BoxJS 的任何事…", text: $input)
                .submitLabel(.send)
                .onSubmit { send(input) }
        }
    }

    private var canSend: Bool {
        assistant.canSend
            && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !assistant.pendingAttachments.isEmpty)
    }

    private func send(_ text: String) {
        guard settings.isConfigured else {
            showSettings = true
            return
        }
        guard assistant.canSend,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !assistant.pendingAttachments.isEmpty else { return }
        Vibration.light.vibrate()
        assistant.send(text)
        if text == input { input = "" }
    }

    // MARK: - Setup

    private var setupPrompt: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 44, weight: .medium))
                .foregroundColor(.accent)
            VStack(spacing: 8) {
                Text("配置 AI 助手")
                    .font(.system(size: 20, weight: .bold))
                    .relayWallpaperAwareForeground(.textPrimary)
                Text("填写 API 地址和 API Key，选择 OpenAI 或 Anthropic 协议，助手就能帮你查看、修改 BoxJS 数据和运行脚本。")
                    .font(.system(size: 14))
                    .multilineTextAlignment(.center)
                    .relayWallpaperAwareForeground(.textSecondary, secondary: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                showSettings = true
            } label: {
                Text("去配置")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.onAccent)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.accent))
            }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }
}

/// Drags on the transcript pull the keyboard down with them (iOS 16+).
private struct InteractiveKeyboardDismiss: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollDismissesKeyboard(.interactively)
        } else {
            content
        }
    }
}
