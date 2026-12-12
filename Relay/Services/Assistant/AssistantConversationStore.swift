//
//  AssistantConversationStore.swift
//  Relay
//
//  Conversations saved as one JSON file each under Application Support.
//  Uses a coalescing single serial writer with explicit flush barriers (async and
//  synchronous for iOS background expiration), delete-wins protection, and cold-start
//  recovery for snapshots interrupted in the background.
//

import Foundation

final class AssistantConversationStore: @unchecked Sendable {
    /// Oldest conversations beyond this are deleted.
    static let limit = 100

    private enum PendingOp {
        case save(AssistantConversation)
        case delete
    }

    private let directory: URL
    private let queue = DispatchQueue(label: "com.relay.assistant.store", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID: PendingOp] = [:]
    private var pendingOrder: [UUID] = []
    private var pendingClearAll = false
    private var scheduled = false
    private var deletedIDs = Set<UUID>()
    // Accessed only by the writer queue.
    private var failedSaves = Set<UUID>()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Assistant/Conversations", isDirectory: true)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    /// Every saved conversation, newest first. Unreadable files are skipped.
    func loadAll() -> [AssistantConversation] {
        loadAllWithRecovery().conversations
    }

    /// Loads all saved conversations and recovers any in-progress snapshot left behind
    /// when the process was terminated in the background. Returns the newest recovered
    /// conversation id (if any) so the UI can reopen it.
    func loadAllWithRecovery() -> (conversations: [AssistantConversation], recoveredID: UUID?) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var conversations: [AssistantConversation] = []
        var newestRecovered: (id: UUID, updatedAt: Date)?

        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? Self.decoder.decode(AssistantConversation.self, from: data) else { continue }
            let result = decoded.recoveringInterrupted()
            if result.changed {
                save(result.conversation)
            }
            if result.changed || result.conversation.messages.last?.hasContinuation == true {
                if newestRecovered == nil || result.conversation.updatedAt > newestRecovered!.updatedAt {
                    newestRecovered = (result.conversation.id, result.conversation.updatedAt)
                }
            }
            conversations.append(result.conversation)
        }
        conversations.sort { $0.updatedAt > $1.updatedAt }
        return (conversations, newestRecovered?.id)
    }

    func save(_ conversation: AssistantConversation) {
        lock.lock()
        guard !deletedIDs.contains(conversation.id) else {
            lock.unlock()
            return
        }
        if pending[conversation.id] == nil {
            pendingOrder.append(conversation.id)
        }
        pending[conversation.id] = .save(conversation)
        scheduleDrainLocked()
        lock.unlock()
    }

    func delete(_ id: UUID) {
        lock.lock()
        deletedIDs.insert(id)
        if pending[id] == nil {
            pendingOrder.append(id)
        }
        pending[id] = .delete
        scheduleDrainLocked()
        lock.unlock()
    }

    func isDeleted(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return deletedIDs.contains(id)
    }

    func deleteAll(alsoForget extraIDs: [UUID] = []) {
        lock.lock()
        deletedIDs.formUnion(pending.keys)
        deletedIDs.formUnion(extraIDs)
        pending.removeAll()
        pendingOrder.removeAll()
        pendingClearAll = true
        scheduleDrainLocked()
        lock.unlock()
    }

    /// Waits without blocking the main thread until all previously queued writes finish.
    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// Waits for a queued checkpoint and reports whether the latest save succeeded.
    func flushCheckpoint(for id: UUID) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: !failedSaves.contains(id) && !isDeleted(id))
            }
        }
    }

    /// Synchronously blocks until all previously queued writes finish.
    /// Used inside `beginBackgroundTask` expiration handlers before the OS suspends the process.
    func flushNow() {
        queue.sync {}
    }

    // MARK: - Writer

    private func scheduleDrainLocked() {
        guard !scheduled else { return }
        scheduled = true
        queue.async { [self] in drain() }
    }

    private func drain() {
        lock.lock()
        scheduled = false
        let clear = pendingClearAll
        pendingClearAll = false
        let order = pendingOrder
        let ops = pending
        pendingOrder.removeAll()
        pending.removeAll()
        lock.unlock()

        if clear {
            failedSaves.removeAll()
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == "json" {
                try? FileManager.default.removeItem(at: url)
            }
        }
        for id in order {
            guard let op = ops[id] else { continue }
            let url = fileURL(id)
            switch op {
            case .save(let conversation):
                do {
                    let data = try Self.encoder.encode(conversation)
                    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    failedSaves.remove(id)
                } catch {
                    failedSaves.insert(id)
                }
            case .delete:
                failedSaves.remove(id)
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }
}
