//
//  AssistantViewModel.swift
//  Relay
//
//  Runs the assistant's agent loop: stream a model turn, run the tools it asks for
//  (pausing for the user's approval on writes), send the results back, and repeat
//  until the model answers without calling a tool.
//

import Foundation
import SwiftUI

@MainActor
final class AssistantViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case streaming
        case runningTool(String)
        case awaitingApproval
    }

    @Published private(set) var conversation = AssistantConversation()
    /// Saved conversations, newest first.
    @Published private(set) var history: [AssistantConversation]
    /// The reply being produced, shown after `conversation.messages`.
    @Published private(set) var active: AssistantMessage?
    @Published private(set) var phase: Phase = .idle
    /// Set from an approval card: run every tool in this conversation without asking.
    @Published private(set) var approvesAllInConversation = false
    /// Files picked for the next message, already stored in the conversation's folder.
    @Published private(set) var pendingAttachments: [AssistantFile] = []
    /// Picked files still being read and converted.
    @Published private(set) var importingAttachments = 0

    weak var boxModel: BoxJsViewModel?

    var isRunning: Bool { runTask != nil }

    private let settings: AssistantSettings
    private let store: AssistantConversationStore
    let fileStore: AssistantFileStore
    /// Attachment contents already read for requests, by file id.
    private var attachmentCache: [UUID: LLMAttachmentContent] = [:]
    private var runTask: Task<Void, Never>?
    private var approvals: [String: CheckedContinuation<Bool, Never>] = [:]
    private var draft: AssistantMessage?
    private var publishScheduled = false
    private var toolbox: AssistantToolbox?

    /// Model turns per user message before the loop pauses.
    static let maxSteps = 24
    /// User turns of history sent with each request.
    static let contextTurns = 16
    /// Files one message can carry.
    static let maxAttachments = 10

    init(settings: AssistantSettings = .shared, store: AssistantConversationStore = AssistantConversationStore(),
         fileStore: AssistantFileStore = AssistantFileStore()) {
        self.settings = settings
        self.store = store
        self.fileStore = fileStore
        history = store.loadAll()
    }

    // MARK: - Conversation

    var canSend: Bool { runTask == nil && importingAttachments == 0 }

    /// Sends `text` with the pending attachments. `title` names a new conversation
    /// (otherwise its first line does).
    func send(_ text: String, title: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = pendingAttachments
        guard canSend, !trimmed.isEmpty || !files.isEmpty else { return }
        if conversation.messages.isEmpty {
            conversation.title = Self.title(from: title ?? (trimmed.isEmpty ? files[0].name : trimmed))
        }
        conversation.messages.append(.user(trimmed, attachments: files))
        pendingAttachments = []
        persist()
        start()
    }

    // MARK: - Files

    /// Where a file of the current conversation is on disk.
    func fileURL(for file: AssistantFile) -> URL {
        fileStore.url(for: file, in: conversation.id)
    }

    /// Adds picked files to the next message. Returns a message for each one that
    /// could not be added.
    func attachFiles(_ urls: [URL]) async -> [String] {
        await attach(urls) { url in
            try await Task.detached(priority: .userInitiated) {
                try AssistantAttachmentImport.prepareFile(at: url)
            }.value
        }
    }

    /// Adds photos picked from the library to the next message.
    func attachImages(_ providers: [NSItemProvider]) async -> [String] {
        await attach(providers) { provider in
            try await AssistantAttachmentImport.prepareImage(from: provider)
        }
    }

    /// Adds text the app put together (a run's log, say) to the next message as a
    /// text file: the user sees what is sent, and the model reads it like any
    /// attachment. Returns whether it was added.
    @discardableResult
    func attachText(_ text: String, name: String) -> Bool {
        guard pendingAttachments.count + importingAttachments < Self.maxAttachments,
              let file = try? fileStore.save(Data(text.utf8), name: name, kind: .text,
                                             mimeType: AssistantFileStore.mimeType(forTextFile: name),
                                             in: conversation.id)
        else { return false }
        pendingAttachments.append(file)
        return true
    }

    func removePendingAttachment(_ file: AssistantFile) {
        pendingAttachments.removeAll { $0.id == file.id }
        fileStore.remove(file, in: conversation.id)
    }

    private func attach<Input>(_ inputs: [Input],
                               prepare: (Input) async throws -> AssistantAttachmentImport.Prepared) async -> [String] {
        let room = Self.maxAttachments - pendingAttachments.count - importingAttachments
        guard room > 0 else { return ["每条消息最多 \(Self.maxAttachments) 个附件"] }
        var errors: [String] = []
        if inputs.count > room { errors.append("每条消息最多 \(Self.maxAttachments) 个附件，多出的已忽略") }
        let conversationID = conversation.id
        for input in inputs.prefix(room) {
            importingAttachments += 1
            defer { importingAttachments -= 1 }
            do {
                let prepared = try await prepare(input)
                let file = try fileStore.save(prepared.data, name: prepared.name, kind: prepared.kind,
                                              mimeType: prepared.mimeType, extractedText: prepared.extractedText,
                                              in: conversationID)
                // The user may have moved to another conversation meanwhile.
                guard conversation.id == conversationID else {
                    fileStore.remove(file, in: conversationID)
                    continue
                }
                pendingAttachments.append(file)
            } catch {
                errors.append((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        return errors
    }

    /// Drops what was picked but not sent: leaving a conversation discards it.
    private func discardPendingAttachments() {
        for file in pendingAttachments { fileStore.remove(file, in: conversation.id) }
        pendingAttachments = []
    }

    /// The contents of the attachments in `messages`, read once per file.
    private func attachmentContents(for messages: [AssistantMessage]) -> [UUID: LLMAttachmentContent] {
        var contents: [UUID: LLMAttachmentContent] = [:]
        for file in messages.flatMap(\.attachments) {
            if let cached = attachmentCache[file.id] {
                contents[file.id] = cached
            } else if let content = fileStore.content(of: file, in: conversation.id) {
                attachmentCache[file.id] = content
                contents[file.id] = content
            }
        }
        return contents
    }

    /// Re-runs the step that failed. Earlier steps (and the tools they ran) stay.
    func retry() {
        guard runTask == nil, conversation.messages.last?.error != nil else { return }
        conversation.messages.removeLast()
        start()
    }

    func stop() {
        runTask?.cancel()
        resolveAllApprovals(false)
    }

    func newConversation() {
        guard runTask == nil else { return }
        discardPendingAttachments()
        conversation = AssistantConversation()
        approvesAllInConversation = false
        attachmentCache = [:]
    }

    func open(_ id: UUID) {
        guard id != conversation.id else { return }
        Task {
            await stopAndWait()
            guard let found = history.first(where: { $0.id == id }) else { return }
            discardPendingAttachments()
            conversation = found
            approvesAllInConversation = false
            attachmentCache = [:]
        }
    }

    func delete(_ id: UUID) {
        Task {
            if conversation.id == id {
                await stopAndWait()
                discardPendingAttachments()
                conversation = AssistantConversation()
                approvesAllInConversation = false
                attachmentCache = [:]
            }
            store.delete(id)
            fileStore.removeAll(in: id)
            history.removeAll { $0.id == id }
        }
    }

    func deleteAll() {
        Task {
            await stopAndWait()
            discardPendingAttachments()
            for item in history {
                store.delete(item.id)
                fileStore.removeAll(in: item.id)
            }
            history.removeAll()
            conversation = AssistantConversation()
            approvesAllInConversation = false
            attachmentCache = [:]
        }
    }

    /// Stops a running turn and waits until it has wound down and saved, so its last
    /// reply lands in the conversation it belongs to before another one is shown.
    private func stopAndWait() async {
        guard let task = runTask else { return }
        stop()
        await task.value
    }

    // MARK: - Approvals

    /// The user's answer on an approval card.
    enum ApprovalDecision {
        case deny
        /// Just this call.
        case once
        /// Every tool, for the rest of this conversation.
        case conversation
        /// This tool from now on: recorded in the settings' tool permissions.
        case always
    }

    func resolveApproval(_ callID: String, _ decision: ApprovalDecision) {
        switch decision {
        case .conversation:
            approvesAllInConversation = true
        case .always:
            if let name = draft?.toolCalls.first(where: { $0.id == callID })?.name {
                settings.setPermission(.allow, for: name)
            }
        case .deny, .once:
            break
        }
        approvals.removeValue(forKey: callID)?.resume(returning: decision != .deny)
    }

    func approvalSummary(for call: AssistantToolCall) -> String {
        toolbox?.approvalSummary(for: call) ?? AssistantToolbox.info(for: call.name).title
    }

    private func resolveAllApprovals(_ approved: Bool) {
        let pending = approvals
        approvals.removeAll()
        for continuation in pending.values { continuation.resume(returning: approved) }
    }

    private func waitForApproval(_ callID: String) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    approvals[callID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolveApproval(callID, .deny) }
        }
    }

    // MARK: - Loop

    private func start() {
        runTask = Task { [weak self] in
            await self?.runLoop()
            self?.finishRun()
        }
    }

    private func finishRun() {
        runTask = nil
        draft = nil
        active = nil
        phase = .idle
        resolveAllApprovals(false)
        persist()
    }

    private func runLoop() async {
        guard let endpoint = settings.endpoint else {
            append(AssistantMessage(role: .assistant, error: "请先在助手设置中填写 API 地址、API Key 和模型"))
            return
        }
        guard let boxModel else {
            append(AssistantMessage(role: .assistant, error: "BoxJS 数据尚未就绪"))
            return
        }
        let toolbox = self.toolbox ?? AssistantToolbox(boxModel: boxModel)
        self.toolbox = toolbox
        let system = AssistantPrompt.system(boxModel: boxModel, customInstructions: settings.config.customInstructions)

        for _ in 0..<Self.maxSteps {
            draft = AssistantMessage(role: .assistant, model: endpoint.model)
            active = draft
            phase = .connecting

            let messages = conversation.recentMessages(turns: Self.contextTurns)
            let request = LLMRequest(
                endpoint: endpoint,
                system: system,
                messages: messages,
                tools: AssistantToolbox.specs,
                attachments: attachmentContents(for: messages)
            )
            var result: LLMTurnResult?
            do {
                for try await event in LLMClient.stream(request) {
                    if case .completed(let turn) = event {
                        result = turn
                    } else {
                        apply(event)
                    }
                }
            } catch {
                if Task.isCancelled || Self.isCancellation(error) {
                    interruptDraft(note: "已停止")
                } else {
                    interruptDraft(error: Self.describe(error))
                    appLog(.error, category: .viewModel, "[assistant] \(endpoint.style.rawValue) \(endpoint.model): \(Self.describe(error))")
                }
                return
            }
            guard !Task.isCancelled else {
                interruptDraft(note: "已停止")
                return
            }
            guard let result else {
                interruptDraft(error: LLMError.emptyResponse.errorDescription ?? "")
                return
            }

            var message = draft ?? AssistantMessage(role: .assistant)
            message.blocks = result.blocks
            message.toolCalls = result.toolCalls
            message.replay = result.replay
            message.model = result.model ?? endpoint.model
            message.note = Self.note(for: result.stopReason)
            draft = message
            active = message

            guard result.stopReason == .toolUse, !message.toolCalls.isEmpty else {
                commitDraft()
                return
            }
            toolbox.fileContext = .init(conversationID: conversation.id, attachments: conversation.attachments,
                                        store: fileStore)
            let finished = await runTools(toolbox)
            commitDraft()
            guard finished else { return }
        }
        append(AssistantMessage(role: .assistant, note: "已连续执行 \(Self.maxSteps) 步，回复「继续」可接着完成"))
    }

    /// Runs the draft's tool calls in order. Returns `false` when the user stopped.
    private func runTools(_ toolbox: AssistantToolbox) async -> Bool {
        let calls = draft?.toolCalls ?? []
        for call in calls {
            guard !Task.isCancelled else {
                cancelUnfinishedCalls()
                return false
            }
            let info = AssistantToolbox.info(for: call.name)
            let permission = info.requiresApproval ? settings.permission(for: call.name) : .allow
            if permission == .deny {
                updateCall(call.id) {
                    $0.status = .denied
                    $0.output = "用户已在设置中拒绝「\(info.title)」，不要再尝试。如确有需要，请用户到 AI 设置的「工具权限」里修改。"
                }
                continue
            }
            if permission == .ask && !approvesAllInConversation {
                updateCall(call.id) { $0.status = .awaitingApproval }
                phase = .awaitingApproval
                #if canImport(UIKit)
                Vibration.light.vibrate()
                #endif
                let approved = await waitForApproval(call.id)
                guard !Task.isCancelled else {
                    cancelUnfinishedCalls()
                    return false
                }
                guard approved else {
                    updateCall(call.id) {
                        $0.status = .denied
                        $0.output = "用户拒绝执行此操作。"
                    }
                    continue
                }
            }
            updateCall(call.id) { $0.status = .running }
            phase = .runningTool(info.title)
            let outcome = await toolbox.execute(call)
            updateCall(call.id) {
                $0.status = outcome.isError ? .failed : .succeeded
                $0.output = outcome.output
                $0.file = outcome.file
            }
        }
        return !Task.isCancelled
    }

    // MARK: - Draft

    private func apply(_ event: LLMStreamEvent) {
        guard var message = draft else { return }
        switch event {
        case .textDelta(let text):
            Self.append(text, kind: .text, to: &message)
        case .thinkingDelta(let text):
            Self.append(text, kind: .thinking, to: &message)
        case .toolCallStarted(let id, let name):
            message.blocks.append(AssistantBlock(id: "b\(message.blocks.count)", kind: .toolCall, text: id))
            message.toolCalls.append(AssistantToolCall(id: id, name: name, arguments: ""))
        case .toolCallArgumentsDelta(let id, let delta):
            if let index = message.toolCalls.firstIndex(where: { $0.id == id }) {
                message.toolCalls[index].arguments += delta
            }
        case .completed:
            break
        }
        draft = message
        if phase == .connecting { phase = .streaming }
        schedulePublish()
    }

    /// Block ids follow `LLMBlockBuilder`, so finished blocks keep the identity their
    /// streamed versions had and their views are not rebuilt.
    private static func append(_ text: String, kind: AssistantBlock.Kind, to message: inout AssistantMessage) {
        guard !text.isEmpty else { return }
        if let last = message.blocks.indices.last, message.blocks[last].kind == kind {
            message.blocks[last].text += text
        } else {
            message.blocks.append(AssistantBlock(id: "b\(message.blocks.count)", kind: kind, text: text))
        }
    }

    /// Streaming deltas arrive far faster than the screen needs them.
    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self else { return }
            self.publishScheduled = false
            if self.draft != nil { self.active = self.draft }
        }
    }

    private func updateCall(_ id: String, _ change: (inout AssistantToolCall) -> Void) {
        guard var message = draft, let index = message.toolCalls.firstIndex(where: { $0.id == id }) else { return }
        change(&message.toolCalls[index])
        draft = message
        active = message
    }

    private func cancelUnfinishedCalls() {
        guard var message = draft else { return }
        for index in message.toolCalls.indices where !message.toolCalls[index].status.isFinished {
            message.toolCalls[index].status = .cancelled
            message.toolCalls[index].output = "操作未执行：用户已停止。"
        }
        message.note = "已停止"
        draft = message
    }

    /// Ends a turn that never completed. Calls still streaming are dropped: they have
    /// no complete arguments and were never run, so nothing may be replayed for them.
    private func interruptDraft(note: String? = nil, error: String? = nil) {
        guard var message = draft else { return }
        let unfinished = Set(message.toolCalls.filter { !$0.status.isFinished }.map(\.id))
        message.toolCalls.removeAll { unfinished.contains($0.id) }
        message.blocks.removeAll { $0.kind == .toolCall && unfinished.contains($0.text) }
        message.replay = nil
        message.note = note
        message.error = error
        draft = message
        commitDraft()
    }

    private func commitDraft() {
        if let message = draft { append(message) }
        draft = nil
        active = nil
    }

    private func append(_ message: AssistantMessage) {
        guard message.hasContent || message.note != nil || message.error != nil else { return }
        conversation.messages.append(message)
        persist()
    }

    private func persist() {
        guard !conversation.messages.isEmpty else { return }
        conversation.updatedAt = Date()
        store.save(conversation)
        history.removeAll { $0.id == conversation.id }
        history.insert(conversation, at: 0)
        if history.count > AssistantConversationStore.limit {
            for old in history[AssistantConversationStore.limit...] {
                store.delete(old.id)
                fileStore.removeAll(in: old.id)
            }
            history.removeSubrange(AssistantConversationStore.limit...)
        }
    }

    // MARK: - Text

    private static func title(from text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count > 30 ? String(line.prefix(30)) + "…" : line
    }

    private static func note(for reason: LLMStopReason) -> String? {
        switch reason {
        case .endTurn, .toolUse: return nil
        case .maxTokens: return "回复达到输出长度上限，已截断"
        case .refusal(let detail): return "模型拒绝了这个请求" + (detail.map { "：\($0)" } ?? "")
        case .other(let reason): return "回复提前结束（\(reason)）"
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "请求超时，请检查网络或 API 地址"
            case .notConnectedToInternet, .networkConnectionLost: return "网络连接已断开"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "无法连接到 API 地址：\(urlError.failingURL?.absoluteString ?? "")"
            case .secureConnectionFailed, .serverCertificateUntrusted: return "HTTPS 连接失败，请检查 API 地址"
            default: break
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
