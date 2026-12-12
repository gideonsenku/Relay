//
//  AssistantViewModel.swift
//  Relay
//
//  Runs the assistant's agent loop: stream a model turn, run the tools it asks for
//  (pausing for the user's approval on writes), send the results back, and repeat
//  until the model answers without calling a tool.
//

import Foundation
import CryptoKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class AssistantViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case streaming
        case waitingForApp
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

    var isRunning: Bool { activeTurn != nil }

    @MainActor private final class Turn {
        let id: UUID
        let conversationID: UUID
        let endpoint: LLMEndpoint?
        let endpointFingerprint: String?
        let boxURLFingerprint: String
        var pushOriginFingerprint: String?
        var stream: LLMStreamControl?
        var suspended = false
        var wasBackgrounded = false
        var incomplete = false
        #if os(iOS)
        var backgroundMode: AssistantBackgroundMode = .standard
        var progress = AssistantActivityProgress()
        var activityPush: AssistantActivityPushConfiguration?
        #endif
        var remoteResponse: AssistantPendingResponse?
        var resumedDraft: AssistantMessage?
        var closed = false
        var dispatchedCallID: String?

        init(conversationID: UUID, endpoint: LLMEndpoint?, endpointFingerprint: String?, resumedDraft: AssistantMessage?) {
            self.id = resumedDraft?.pendingResponse?.turnID ?? resumedDraft?.pendingTools?.turnID ?? UUID()
            self.conversationID = conversationID
            self.endpoint = endpoint
            self.endpointFingerprint = endpointFingerprint
            self.boxURLFingerprint = resumedDraft?.pendingResponse?.boxURLFingerprint
                ?? resumedDraft?.pendingTools?.boxURLFingerprint
                ?? AssistantViewModel.fingerprint(ApiManager.shared.baseURL)
            self.resumedDraft = resumedDraft
            self.remoteResponse = resumedDraft?.pendingResponse
        }
    }

    private let settings: AssistantSettings
    private let store: AssistantConversationStore
    let fileStore: AssistantFileStore
    private let leaseKeeper: AssistantLeaseKeeper
    private let notificationCenter: NotificationCenter?
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// Attachment contents already read for requests, by file id.
    private var attachmentCache: [UUID: LLMAttachmentContent] = [:]
    private var activeTurn: Turn?
    @Published private var runTask: Task<Void, Never>?
    private var runTaskOwner: Turn?
    private var approvals: [String: CheckedContinuation<Bool, Never>] = [:]
    private var cancellingResponses = Set<UUID>()
    private static let cancellationNote = "本机已停止，模型服务尚未确认取消。"
    private var draft: AssistantMessage?
    private var publishScheduled = false
    private var toolbox: AssistantToolbox?

    /// Model turns per user message before the loop pauses.
    static let maxSteps = 24
    /// User turns of history sent with each request.
    static let contextTurns = 16
    /// Files one message can carry.
    static let maxAttachments = 10

    convenience init(settings: AssistantSettings = .shared,
                     store: AssistantConversationStore = AssistantConversationStore(),
                     fileStore: AssistantFileStore = AssistantFileStore()) {
        self.init(settings: settings,
                  store: store,
                  fileStore: fileStore,
                  backgroundTasks: AssistantSystemBackgroundTasks(),
                  notificationCenter: .default)
    }

    init(settings: AssistantSettings = .shared,
         store: AssistantConversationStore = AssistantConversationStore(),
         fileStore: AssistantFileStore = AssistantFileStore(),
         backgroundTasks: AssistantBackgroundTasks?,
         notificationCenter: NotificationCenter? = .default) {
        self.settings = settings
        self.store = store
        self.fileStore = fileStore
        self.notificationCenter = notificationCenter

        final class OwnerBox: @unchecked Sendable { weak var model: AssistantViewModel? }
        let owner = OwnerBox()
        self.leaseKeeper = AssistantLeaseKeeper(background: backgroundTasks, store: store, stopTurn: {
            owner.model?.stopForExpiry()
        })

        let loaded = store.loadAllWithRecovery()
        history = loaded.conversations
        if let recoveredID = loaded.recoveredID,
           let recovered = loaded.conversations.first(where: { $0.id == recoveredID }) {
            conversation = recovered
        }
        #if os(iOS)
        let restorable = Set(history.compactMap { item in
            item.messages.last?.pendingResponse?.turnID ?? item.messages.last?.pendingTools?.turnID
        })
        AssistantLiveActivity.shared.endOrphans(keeping: settings.backgroundMode == .hidden ? [] : restorable)
        #endif
        owner.model = self

        if let notificationCenter {
            #if canImport(UIKit)
            lifecycleObservers.append(
                notificationCenter.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.enteredBackground() }
                }
            )
            lifecycleObservers.append(
                notificationCenter.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.willTerminate() }
                }
            )
            lifecycleObservers.append(
                notificationCenter.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.resumePendingResponse() }
                }
            )
            #elseif os(macOS)
            lifecycleObservers.append(
                notificationCenter.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.willTerminate() }
                }
            )
            #endif
        }
    }

    deinit {
        for token in lifecycleObservers {
            notificationCenter?.removeObserver(token)
        }
    }

    // MARK: - Conversation

    var hasPendingResponse: Bool { conversation.messages.last?.hasContinuation == true }
    var canRetry: Bool { activeTurn == nil && runTask == nil && importingAttachments == 0 }
    var canSend: Bool { canRetry && !hasPendingResponse }

    /// A caller may supply a title for a new conversation, for example from a script run.
    func send(_ text: String, title: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = pendingAttachments
        guard canSend, !trimmed.isEmpty || !files.isEmpty else { return }
        conversation.appendUserMessage(trimmed, attachments: files, title: title)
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

    /// Re-runs a failed, stopped, or interrupted step. Earlier steps (and any tools
    /// that already succeeded) stay in the transcript.
    func retry() {
        guard canRetry, let last = conversation.messages.last, last.role == .assistant, last.isRetryable else { return }
        if last.hasContinuation || last.pendingCancellation != nil {
            resumePendingResponse()
            return
        }
        if let expected = last.boxURLFingerprint, expected != Self.fingerprint(ApiManager.shared.baseURL) {
            conversation.messages[conversation.messages.count - 1].error = "请切回原来的 BoxJS 地址，再重试。"
            persist()
            return
        }
        if !last.hasSuccessfulTools {
            conversation.messages.removeLast()
        }
        start()
    }

    func stop() {
        if activeTurn != nil {
            stopCurrentTurn(releaseLease: true)
        } else if hasPendingResponse {
            let index = conversation.messages.count - 1
            let remote = conversation.messages[index].pendingResponse
            if let pending = conversation.messages[index].pendingTools {
                #if os(iOS)
                AssistantLiveActivity.shared.end(turnID: pending.turnID, phase: .stopped)
                #endif
                for i in conversation.messages[index].toolCalls.indices {
                    conversation.messages[index].toolCalls[i].markInterrupted(cancelledOutput: "操作未执行：用户已停止。")
                }
            }
            conversation.messages[index].pendingTools = nil
            conversation.messages[index].pendingResponse = nil
            conversation.messages[index].isInProgress = nil
            conversation.messages[index].error = nil
            conversation.messages[index].pendingCancellation = remote
            conversation.messages[index].note = remote == nil ? "已停止" : Self.cancellationNote
            persist()
            if let remote { cancelRemoteResponse(remote, endpoint: settings.endpoint) }
        }
    }

    func newConversation() {
        guard activeTurn == nil else { return }
        discardPendingAttachments()
        conversation = AssistantConversation()
        approvesAllInConversation = false
        attachmentCache = [:]
    }

    func open(_ id: UUID) {
        guard id != conversation.id, let found = history.first(where: { $0.id == id }) else { return }
        if let turn = activeTurn, turn.remoteResponse != nil {
            pauseRemoteTurn(turn)
        } else if activeTurn != nil {
            stop()
        }
        discardPendingAttachments()
        conversation = found
        approvesAllInConversation = false
        attachmentCache = [:]
        resumePendingResponse()
    }

    func delete(_ id: UUID) {
        store.delete(id)
        if conversation.id == id {
            stop()
            discardPendingAttachments()
            conversation = AssistantConversation()
            approvesAllInConversation = false
            attachmentCache = [:]
        } else if let saved = history.first(where: { $0.id == id }) {
            discardContinuation(in: saved)
        }
        fileStore.removeAll(in: id)
        history.removeAll { $0.id == id }
    }

    func deleteAll() {
        let ids = Set(history.map(\.id) + [conversation.id])
        store.deleteAll(alsoForget: Array(ids))
        stop()
        for saved in history where saved.id != conversation.id {
            discardContinuation(in: saved)
        }
        discardPendingAttachments()
        for id in ids { fileStore.removeAll(in: id) }
        history.removeAll()
        conversation = AssistantConversation()
        approvesAllInConversation = false
        attachmentCache = [:]
    }

    private func discardContinuation(in saved: AssistantConversation) {
        if let pending = saved.messages.last?.pendingResponse {
            cancelRemoteResponse(pending, endpoint: settings.endpoint)
        }
        #if os(iOS)
        if let pending = saved.messages.last?.pendingTools {
            AssistantLiveActivity.shared.end(turnID: pending.turnID, phase: .stopped)
        }
        #endif
    }

    // MARK: - Background

    /// Persists an in-flight snapshot on disk without disturbing the active stream or UI,
    /// and holds a short background lease until the write lands.
    func enteredBackground() {
        guard checkpointLive() else { return }
        activeTurn?.wasBackgrounded = true
        appLog(.info, category: .viewModel, "[assistant] entered background mid-turn: snapshot saved")
        leaseKeeper.holdForSnapshot()
    }

    private func willTerminate() {
        if let turn = activeTurn, turn.remoteResponse != nil || phase == .awaitingApproval || phase == .waitingForApp {
            checkpointLive()
        } else if activeTurn != nil {
            stop()
        }
        store.flushNow()
    }

    private func stopForExpiry() {
        if let turn = activeTurn, turn.remoteResponse != nil {
            pauseRemoteTurn(turn, releaseLease: false)
            return
        }
        guard let turn = activeTurn else { return }
        // No response ID to retrieve. Preserve the reader and pause at the next
        // boundary instead of resubmitting a prompt or repeating a write.
        turn.suspended = true
        checkpointLive()
        appLog(.info, category: .viewModel, "[assistant] background time expired, saved turn")
    }

    private func stopCurrentTurn(releaseLease: Bool) {
        guard let turn = activeTurn, !turn.closed else { return }
        #if os(iOS)
        if turn.remoteResponse == nil {
            AssistantLiveActivity.shared.end(turnID: turn.id, phase: .stopped)
        }
        #endif
        turn.closed = true
        activeTurn = nil
        resolveAllApprovals(false)
        if draft == nil { draft = turn.resumedDraft }
        let hasCompleteTools = draft?.pendingTools != nil || phase == .awaitingApproval || phase == .waitingForApp
        draft?.pendingResponse = nil
        draft?.pendingTools = nil
        draft?.pendingCancellation = turn.remoteResponse
        draft?.isInProgress = nil
        if draft != nil {
            if case .runningTool = phase {
                interruptToolCalls(dispatchedCallID: turn.dispatchedCallID)
                commitDraft()
            } else if hasCompleteTools {
                interruptToolCalls(dispatchedCallID: nil)
                commitDraft()
            } else {
                interruptDraft(note: turn.remoteResponse == nil ? "已停止" : Self.cancellationNote)
            }
        } else {
            append(AssistantMessage(role: .assistant, note: "已停止"))
        }
        draft = nil
        active = nil
        phase = .idle
        runTask?.cancel()
        if let pending = turn.remoteResponse { cancelRemoteResponse(pending, endpoint: turn.endpoint) }
        if releaseLease {
            leaseKeeper.turnActivity(false, success: false)
        }
    }

    /// Writes the active draft (including streamed text/thinking/completed tools) to disk
    /// marked `isInProgress`, without mutating `conversation` or `history` in memory.
    @discardableResult
    func checkpointLive() -> Bool {
        guard let turn = activeTurn, !turn.closed, !conversation.messages.isEmpty else { return false }
        store.save(snapshot(for: turn))
        return true
    }

    private func snapshot(for turn: Turn) -> AssistantConversation {
        var snapshot = conversation
        snapshot.updatedAt = Date()
        if var message = draft ?? turn.resumedDraft {
            if turn.remoteResponse != nil || phase == .connecting || phase == .streaming {
                let unfinished = Set(message.toolCalls.filter { !$0.status.isFinished }.map(\.id))
                if !unfinished.isEmpty {
                    message.toolCalls.removeAll { unfinished.contains($0.id) }
                    message.blocks.removeAll { $0.kind == .toolCall && unfinished.contains($0.text) }
                }
                message.replay = nil
            }
            message.isInProgress = true
            message.pendingResponse = turn.remoteResponse
            if turn.remoteResponse == nil, let endpoint = turn.endpoint,
               phase == .awaitingApproval || phase == .waitingForApp,
               !message.toolCalls.isEmpty, turn.dispatchedCallID == nil {
                message.pendingTools = AssistantPendingTools(
                    turnID: turn.id, endpointFingerprint: Self.toolEndpointFingerprint(endpoint),
                    boxURLFingerprint: turn.boxURLFingerprint, usesRemoteResponses: turn.endpointFingerprint != nil,
                    pushOriginFingerprint: turn.pushOriginFingerprint)
            }
            snapshot.messages.append(message)
        } else {
            var message = AssistantMessage(role: .assistant, isInProgress: true)
            message.pendingResponse = turn.remoteResponse
            snapshot.messages.append(message)
        }
        return snapshot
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

    func resumePendingResponse() {
        if let turn = activeTurn {
            if phase != .awaitingApproval && phase != .waitingForApp {
                turn.suspended = false
                if leaseKeeper.holdsTurn {
                    leaseKeeper.didBecomeActive()
                } else {
                    beginExecution(for: turn)
                }
            }
            if turn.wasBackgrounded, turn.remoteResponse != nil {
                // Only the stream reader is interrupted. The same run loop takes
                // over by GET and remains the sole owner of any returned tools.
                #if os(iOS)
                reportActivity(.retrieving, for: turn)
                #endif
                turn.stream?.recoverByID()
            }
            turn.wasBackgrounded = false
            return
        }
        guard canRetry, boxModel != nil, let saved = conversation.messages.last else { return }
        if let pending = saved.pendingCancellation {
            cancelRemoteResponse(pending, endpoint: settings.endpoint)
            return
        }
        guard saved.hasContinuation else { return }
        let settingsMatch: Bool
        if let pending = saved.pendingTools {
            settingsMatch = settings.endpoint.map(Self.toolEndpointFingerprint) == pending.endpointFingerprint
                && Self.fingerprint(ApiManager.shared.baseURL) == pending.boxURLFingerprint
        } else {
            settingsMatch = settings.endpoint.flatMap(Self.fingerprint(for:)) == saved.pendingResponse?.endpointFingerprint
        }
        guard settingsMatch else {
            conversation.messages[conversation.messages.count - 1].error = saved.pendingTools == nil
                ? "请恢复提交时的 Responses API 设置，再接收后台回复。"
                : "请恢复原来的模型和 BoxJS 地址，再继续执行工具。"
            persist()
            return
        }
        conversation.messages.removeLast()
        start(resuming: saved)
    }

    private static func toolEndpointFingerprint(_ endpoint: LLMEndpoint) -> String {
        fingerprint([endpoint.style.rawValue, endpoint.baseURL, endpoint.model].joined(separator: "\n"))
    }

    private static func fingerprint(for endpoint: LLMEndpoint) -> String? {
        guard endpoint.style == .openAIResponses,
              let url = try? LLMURL.resolve(base: endpoint.baseURL, style: endpoint.style, target: .generate),
              url.path.lowercased().hasSuffix("/responses") else { return nil }
        return fingerprint(url.absoluteString)
    }

    private static func fingerprint(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    private func start(resuming saved: AssistantMessage? = nil) {
        let endpoint = settings.endpoint
        #if os(iOS)
        let remote = saved?.pendingTools?.usesRemoteResponses ?? (saved?.pendingResponse != nil || settings.config.continuesInBackground)
        #else
        let remote = saved?.pendingResponse != nil
        #endif
        let fingerprint = remote ? endpoint.flatMap(Self.fingerprint(for:)) : nil
        let turn = Turn(conversationID: conversation.id, endpoint: endpoint,
                        endpointFingerprint: fingerprint, resumedDraft: saved)
        activeTurn = turn
        #if os(iOS)
        turn.backgroundMode = settings.backgroundMode
        if turn.backgroundMode == .standard, fingerprint != nil, let push = settings.activityPushConfiguration {
            let origin = Self.fingerprint(push.origin.absoluteString)
            let previous = saved?.pendingResponse?.pushOriginFingerprint ?? saved?.pendingTools?.pushOriginFingerprint
            if saved == nil || previous == origin {
                turn.pushOriginFingerprint = origin
                turn.activityPush = push
            }
        }
        #endif
        beginExecution(for: turn)
        runTaskOwner = turn
        runTask = Task { [weak self] in
            await self?.runLoop(for: turn)
            self?.finishRun(for: turn)
        }
    }

    private func beginExecution(for turn: Turn) {
        #if os(iOS)
        // A resumed turn may already own an ActivityKit card after a rejected
        // system request. Reuse it across approvals instead of adding a second one.
        if turn.backgroundMode == .continued, AssistantLiveActivity.shared.hasActivity(turnID: turn.id) {
            turn.backgroundMode = .standard
        }
        let title = conversation.activityTitle
        leaseKeeper.turnActivity(true, mode: turn.backgroundMode, title: title) { [weak self, weak turn] in
            guard let self, let turn, self.activeTurn === turn, self.settings.backgroundMode != .hidden else { return }
            // A denied system request falls back to this same live progress feed.
            turn.backgroundMode = .standard
            let activity = AssistantLiveActivity.shared
            let status = turn.progress.last ?? AssistantActivityStatus(
                phase: turn.remoteResponse == nil ? .connecting : .retrieving, step: turn.progress.step)
            activity.start(conversationID: turn.conversationID, turnID: turn.id, title: title,
                           status: status, push: turn.activityPush)
            if let pending = turn.remoteResponse {
                activity.track(conversationID: turn.conversationID, turnID: turn.id,
                               responseID: pending.id, push: turn.activityPush)
            }
        }
        #else
        leaseKeeper.turnActivity(true)
        #endif
    }

    #if os(iOS)
    private func reportActivity(_ phase: AssistantActivityPhase, for turn: Turn,
                                toolName: String? = nil, newCharacters: Int = 0) {
        guard activeTurn === turn, !turn.closed, turn.backgroundMode != .hidden else { return }
        // Unknown names come from the model. Only expose local catalog labels
        // and symbols, never arguments, prompt text, or streamed content.
        let tool = toolName.flatMap { name in
            AssistantToolbox.specs.contains { $0.name == name } ? AssistantToolbox.info(for: name) : nil
        }
        guard let status = turn.progress.update(phase, toolTitle: tool?.title, toolIcon: tool?.icon,
                                                newCharacters: newCharacters) else { return }
        leaseKeeper.updateStatus(status.title)
        if turn.backgroundMode == .standard {
            AssistantLiveActivity.shared.update(conversationID: turn.conversationID, turnID: turn.id, status: status)
        }
    }
    #endif

    private func pauseRemoteTurn(_ turn: Turn, error: String? = nil, releaseLease: Bool = true) {
        guard activeTurn === turn, turn.remoteResponse != nil else { return }
        #if os(iOS)
        reportActivity(.remote, for: turn)
        #endif
        if draft == nil { draft = turn.resumedDraft }
        draft?.note = "后台回复可继续接收"
        draft?.error = error
        conversation = snapshot(for: turn)
        turn.closed = true
        activeTurn = nil
        draft = nil
        active = nil
        phase = .idle
        runTask?.cancel()
        runTaskOwner = nil
        runTask = nil
        persist()
        if releaseLease { leaseKeeper.turnActivity(false) }
    }

    private func recordRemoteResponse(_ id: String, for turn: Turn) async {
        guard let endpoint = turn.endpoint, let fingerprint = turn.endpointFingerprint else { return }
        let pending = AssistantPendingResponse(id: id, turnID: turn.id, endpointFingerprint: fingerprint,
                                               boxURLFingerprint: turn.boxURLFingerprint,
                                               pushOriginFingerprint: turn.pushOriginFingerprint)
        guard activeTurn === turn, !turn.closed else {
            cancelRemoteResponse(pending, endpoint: endpoint)
            return
        }
        turn.remoteResponse = pending
        let queued = checkpointLive()
        #if os(iOS)
        if phase == .connecting { reportActivity(.remote, for: turn) }
        AssistantLiveActivity.shared.track(conversationID: turn.conversationID, turnID: turn.id, responseID: id,
                                           push: turn.activityPush)
        #endif
        if queued, !(await store.flushCheckpoint(for: turn.conversationID)) {
            appLog(.warning, category: .viewModel, "[assistant] could not save provider response checkpoint")
        }
    }

    private func cancelRemoteResponse(_ pending: AssistantPendingResponse, endpoint: LLMEndpoint?) {
        #if os(iOS)
        AssistantLiveActivity.shared.end(turnID: pending.turnID, phase: .stopped)
        #endif
        guard let endpoint, Self.fingerprint(for: endpoint) == pending.endpointFingerprint,
              cancellingResponses.insert(pending.turnID).inserted else { return }
        Task {
            defer { cancellingResponses.remove(pending.turnID) }
            do {
                try await LLMClient.cancelBackgroundResponse(pending.id, endpoint: endpoint)
                guard let index = history.firstIndex(where: { conversation in
                    conversation.messages.contains { $0.pendingCancellation == pending }
                }) else { return }
                var saved = history[index]
                guard let row = saved.messages.firstIndex(where: { $0.pendingCancellation == pending }) else { return }
                saved.messages[row].pendingCancellation = nil
                saved.messages[row].note = "已停止"
                history[index] = saved
                if conversation.id == saved.id {
                    conversation = saved
                    if !checkpointLive() { store.save(saved) }
                } else {
                    store.save(saved)
                }
            } catch {
                appLog(.warning, category: .viewModel, "[assistant] could not cancel provider background response")
            }
        }
    }

    private func finishRun(for turn: Turn) {
        guard runTaskOwner === turn else { return }
        runTaskOwner = nil
        runTask = nil
        guard activeTurn === turn else {
            if conversation.id != turn.conversationID { resumePendingResponse() }
            return
        }
        turn.closed = true
        activeTurn = nil
        draft = nil
        active = nil
        phase = .idle
        resolveAllApprovals(false)
        persist()
        let reply = conversation.messages.last
        let succeeded = !turn.incomplete && reply?.role == .assistant && reply?.error == nil && reply?.isStoppedOrInterrupted == false
        #if os(iOS)
        let activityPhase: AssistantActivityPhase = reply?.isStoppedOrInterrupted == true ? .stopped : succeeded ? .completed : .failed
        AssistantLiveActivity.shared.end(turnID: turn.id, phase: activityPhase)
        if succeeded && UIApplication.shared.applicationState == .background {
            appLog(.info, category: .viewModel, "[assistant] turn finished in background")
        }
        #endif
        leaseKeeper.turnActivity(false, success: succeeded)
    }

    private func runLoop(for turn: Turn) async {
        guard activeTurn === turn, !turn.closed, conversation.id == turn.conversationID else { return }
        guard let endpoint = turn.endpoint else {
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

        // A restored response still belongs to the original user turn. Its prior
        // tool rounds already consumed part of the budget.
        let previousSteps = conversation.messages.reversed().prefix { $0.role == .assistant }.count
        for step in min(previousSteps, Self.maxSteps)..<Self.maxSteps {
            guard activeTurn === turn, !turn.closed, !Task.isCancelled else { return }
            #if os(iOS)
            turn.progress.beginStep(step + 1)
            #endif
            var message = turn.resumedDraft ?? AssistantMessage(role: .assistant, model: endpoint.model)
            let resumingTools = message.pendingTools != nil
            turn.resumedDraft = nil
            message.note = nil
            message.error = nil
            message.pendingResponse = nil
            message.pendingTools = nil
            message.isInProgress = nil
            message.boxURLFingerprint = turn.boxURLFingerprint
            draft = message
            active = draft

            if !resumingTools {
                phase = .connecting
                let result: LLMTurnResult
                do {
                    result = try await modelStep(for: turn, endpoint: endpoint, system: system)
                } catch {
                    guard activeTurn === turn, !turn.closed else { return }
                    if turn.remoteResponse != nil, !(error is LLMBackgroundResponseError) {
                        pauseRemoteTurn(turn, error: Self.describe(error))
                        return
                    }
                    turn.remoteResponse = nil
                    if case LLMBackgroundResponseError.cancelled = error {
                        interruptDraft(note: "已停止")
                    } else if Task.isCancelled || Self.isCancellation(error) {
                        interruptDraft(note: "已中断")
                    } else {
                        interruptDraft(error: Self.describe(error))
                        appLog(.error, category: .viewModel, "[assistant] \(endpoint.style.rawValue) \(endpoint.model): \(Self.describe(error))")
                    }
                    return
                }
                guard activeTurn === turn, !turn.closed, !Task.isCancelled else { return }
                message.blocks = result.blocks
                message.toolCalls = result.toolCalls
                message.replay = result.replay
                message.model = result.model ?? endpoint.model
                message.note = Self.note(for: result.stopReason)
                draft = message
                active = message
                guard result.stopReason == .toolUse, !message.toolCalls.isEmpty else {
                    turn.incomplete = result.stopReason != .endTurn
                    turn.remoteResponse = nil
                    commitDraft()
                    return
                }
            }

            if turn.remoteResponse != nil, !matchesBox(turn) {
                pauseRemoteTurn(turn, error: "请切回提交时的 BoxJS 地址，再继续执行工具。")
                return
            }
            // The local tool checkpoint now owns recovery, including approval waits.
            #if os(iOS)
            if turn.remoteResponse != nil { AssistantLiveActivity.shared.stopTracking(turnID: turn.id) }
            #endif
            turn.remoteResponse = nil
            toolbox.fileContext = .init(conversationID: turn.conversationID, attachments: conversation.attachments,
                                        store: fileStore)
            let finished = await runTools(toolbox, for: turn)
            guard activeTurn === turn, !turn.closed else { return }
            commitDraft()
            guard finished else { return }
        }
        guard activeTurn === turn, !turn.closed else { return }
        append(AssistantMessage(role: .assistant, note: "已连续执行 \(Self.maxSteps) 步，回复「继续」可接着完成"))
    }

    private func matchesBox(_ turn: Turn) -> Bool {
        turn.boxURLFingerprint == Self.fingerprint(ApiManager.shared.baseURL)
    }

    private func modelStep(for turn: Turn, endpoint: LLMEndpoint, system: String) async throws -> LLMTurnResult {
        if let pending = turn.remoteResponse {
            #if os(iOS)
            reportActivity(.retrieving, for: turn)
            #endif
            return try await LLMClient.resumeBackgroundResponse(pending.id, endpoint: endpoint)
        }
        let messages = conversation.recentMessages(turns: Self.contextTurns)
        var request = LLMRequest(endpoint: endpoint, system: system, messages: messages,
                                 tools: AssistantToolbox.specs, attachments: attachmentContents(for: messages))
        request.background = turn.endpointFingerprint != nil
        checkpointLive()
        guard await store.flushCheckpoint(for: turn.conversationID) else {
            throw LLMError.stream("无法保存对话状态，请重试。")
        }
        if turn.suspended || !leaseKeeper.holdsTurn { await waitForForeground(for: turn) }
        try Task.checkCancellation()
        guard matchesBox(turn) else { throw LLMError.stream("请切回原来的 BoxJS 地址，再重试。") }
        #if os(iOS)
        reportActivity(turn.progress.step == 1 ? .connecting : .analyzing, for: turn)
        #endif
        let control = LLMStreamControl()
        turn.stream = control
        defer { turn.stream = nil }
        for try await event in LLMClient.stream(request, control: control, onBackgroundResponse: { [weak self] id in
            await self?.recordRemoteResponse(id, for: turn)
        }) {
            try Task.checkCancellation()
            guard activeTurn === turn, !turn.closed else { throw CancellationError() }
            leaseKeeper.reportTurnProgress()
            if case .completed(let result) = event { return result }
            #if os(iOS)
            switch event {
            case .thinkingDelta(let text) where !text.isEmpty: reportActivity(.thinking, for: turn)
            case .textDelta(let text) where !text.isEmpty: reportActivity(.generating, for: turn, newCharacters: text.count)
            case .toolCallStarted(_, let name): reportActivity(.preparingTool, for: turn, toolName: name)
            default: break
            }
            #endif
            apply(event)
        }
        throw LLMError.emptyResponse
    }

    private func waitForForeground(for turn: Turn, toolName: String? = nil) async {
        #if os(iOS)
        let activations = NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification)
        if UIApplication.shared.applicationState != .active {
            phase = .waitingForApp
            checkpointLive()
            reportActivity(.waiting, for: turn, toolName: toolName)
            leaseKeeper.holdForSnapshot()
            leaseKeeper.turnActivity(false)
            for await _ in activations where UIApplication.shared.applicationState == .active { break }
        }
        guard activeTurn === turn, !turn.closed, !Task.isCancelled else { return }
        turn.suspended = false
        if !leaseKeeper.holdsTurn { beginExecution(for: turn) }
        #endif
    }

    /// Runs the draft's tool calls in order. Returns `false` when the user stopped.
    private func runTools(_ toolbox: AssistantToolbox, for turn: Turn) async -> Bool {
        guard let message = draft else { return false }
        for call in message.toolCalls where !call.status.isFinished {
            guard activeTurn === turn, !turn.closed, !Task.isCancelled else {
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
            if !call.allowsBackgroundExecution || turn.suspended || !leaseKeeper.holdsTurn {
                await waitForForeground(for: turn, toolName: call.name)
                guard activeTurn === turn, !turn.closed, !Task.isCancelled else { return false }
            }
            if permission == .ask && !approvesAllInConversation {
                updateCall(call.id) { $0.status = .awaitingApproval }
                phase = .awaitingApproval
                #if canImport(UIKit)
                Vibration.light.vibrate()
                #endif
                #if os(iOS)
                reportActivity(.approval, for: turn, toolName: call.name)
                #endif
                // Snapshot before releasing the turn lease so waiting for human approval
                // in the background never triggers the OS background-task expiration timer.
                checkpointLive()
                leaseKeeper.turnActivity(false)
                let approved = await waitForApproval(call.id)
                guard activeTurn === turn, !turn.closed, !Task.isCancelled else {
                    return false
                }
                beginExecution(for: turn)
                guard approved else {
                    updateCall(call.id) {
                        $0.status = .denied
                        $0.output = "用户拒绝执行此操作。"
                    }
                    continue
                }
            }
            // An app-state change can arrive while the checkpoint is being flushed.
            // Repeat the checkpoint after every foreground wait, up to actual dispatch.
            while true {
                updateCall(call.id) { $0.status = .running }
                phase = .runningTool(info.title)
                guard checkpointLive() else { return false }
                let saved = await store.flushCheckpoint(for: turn.conversationID)
                guard activeTurn === turn, !turn.closed, !Task.isCancelled else { return false }
                guard saved else {
                    updateCall(call.id) {
                        $0.status = .failed
                        $0.output = "无法保存工具执行状态。操作未执行。"
                    }
                    interruptToolCalls(dispatchedCallID: nil)
                    return false
                }
                #if os(iOS)
                if UIApplication.shared.applicationState != .active,
                   !call.allowsBackgroundExecution || !leaseKeeper.holdsTurn || turn.suspended {
                    updateCall(call.id) { $0.status = .pending }
                    await waitForForeground(for: turn, toolName: call.name)
                    guard activeTurn === turn, !turn.closed, !Task.isCancelled else { return false }
                    continue
                }
                #endif
                break
            }
            leaseKeeper.reportTurnProgress()
            let boxURL = ApiManager.shared.baseURL
            if !matchesBox(turn) {
                interruptToolCalls(dispatchedCallID: nil)
                draft?.error = "BoxJS 地址已更改，工具已停止。"
                return false
            }
            #if os(iOS)
            reportActivity(.runningTool, for: turn, toolName: call.name)
            #endif
            turn.dispatchedCallID = call.id
            let outcome = await toolbox.execute(call, expectedBoxURL: boxURL)
            turn.dispatchedCallID = nil
            guard activeTurn === turn, !turn.closed, !Task.isCancelled else {
                recordLateSuccess(outcome, in: turn, messageID: message.id, callID: call.id)
                return false
            }
            updateCall(call.id) {
                $0.status = outcome.isError ? .failed : .succeeded
                $0.output = outcome.output
                $0.file = outcome.file
            }
            guard matchesBox(turn) else {
                interruptToolCalls(dispatchedCallID: nil)
                draft?.error = "BoxJS 地址已更改，工具已停止。"
                return false
            }
            leaseKeeper.reportTurnProgress()
            checkpointLive()
        }
        return !Task.isCancelled
    }

    /// A stopped request may still finish. Store a confirmed success in its original
    /// conversation even if the user has opened another one.
    private func recordLateSuccess(_ outcome: AssistantToolOutcome, in turn: Turn, messageID: UUID, callID: String) {
        guard !outcome.isError, outcome.confirmsSuccess, !store.isDeleted(turn.conversationID),
              let conversationIndex = history.firstIndex(where: { $0.id == turn.conversationID })
        else { return }
        var saved = history[conversationIndex]
        guard let messageIndex = saved.messages.firstIndex(where: { $0.id == messageID }),
              let callIndex = saved.messages[messageIndex].toolCalls.firstIndex(where: { $0.id == callID }),
              saved.messages[messageIndex].toolCalls[callIndex].status == .outcomeUnknown
        else { return }
        saved.messages[messageIndex].toolCalls[callIndex].status = .succeeded
        saved.messages[messageIndex].toolCalls[callIndex].output = outcome.output
        saved.messages[messageIndex].toolCalls[callIndex].file = outcome.file
        history[conversationIndex] = saved
        if conversation.id == saved.id { conversation = saved }
        store.save(saved)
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
            if self.activeTurn != nil, self.draft != nil { self.active = self.draft }
        }
    }

    private func updateCall(_ id: String, _ change: (inout AssistantToolCall) -> Void) {
        guard var message = draft, let index = message.toolCalls.firstIndex(where: { $0.id == id }) else { return }
        change(&message.toolCalls[index])
        draft = message
        active = message
    }

    private func interruptToolCalls(dispatchedCallID: String?) {
        guard var message = draft else { return }
        for index in message.toolCalls.indices where !message.toolCalls[index].status.isFinished {
            if message.toolCalls[index].status == .running && message.toolCalls[index].id != dispatchedCallID {
                // Stop can arrive while the pre-dispatch snapshot is still being written.
                message.toolCalls[index].status = .pending
            }
            message.toolCalls[index].markInterrupted(cancelledOutput: "操作未执行：用户已停止。")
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
        guard !conversation.messages.isEmpty, !store.isDeleted(conversation.id) else { return }
        conversation.updatedAt = Date()
        store.save(conversation)
        history.removeAll { $0.id == conversation.id }
        history.insert(conversation, at: 0)
        if history.count > AssistantConversationStore.limit {
            for old in history[AssistantConversationStore.limit...] {
                discardContinuation(in: old)
                store.delete(old.id)
                fileStore.removeAll(in: old.id)
            }
            history.removeSubrange(AssistantConversationStore.limit...)
        }
    }

    // MARK: - Text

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
