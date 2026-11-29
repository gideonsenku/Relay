//
//  AssistantConversationStore.swift
//  Relay
//
//  Conversations saved as one JSON file each under Application Support.
//

import Foundation

final class AssistantConversationStore {
    /// Oldest conversations beyond this are deleted.
    static let limit = 100

    private let directory: URL
    private let queue = DispatchQueue(label: "com.relay.assistant.store", qos: .utility)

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
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { url in
                (try? Data(contentsOf: url)).flatMap { try? Self.decoder.decode(AssistantConversation.self, from: $0) }
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ conversation: AssistantConversation) {
        let url = fileURL(conversation.id)
        queue.async {
            guard let data = try? Self.encoder.encode(conversation) else { return }
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func delete(_ id: UUID) {
        let url = fileURL(id)
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }
}
