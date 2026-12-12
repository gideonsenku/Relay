//
//  AssistantFileStore.swift
//  Relay
//
//  Files in assistant conversations — attachments the user sends and files the
//  assistant exports — stored per conversation under Application Support:
//
//      Assistant/Files/<conversation id>/<file id>/<file name>
//
//  Each file keeps its real name, so previews and the share sheet show it. A PDF's
//  extracted text sits next to it in `.content.txt`. Foundation-only.
//

import Foundation

final class AssistantFileStore: @unchecked Sendable {
    enum StoreError: LocalizedError, Equatable {
        case tooLarge(limit: Int)
        case unreadable(String)
        case conversationDeleted

        var errorDescription: String? {
            switch self {
            case .tooLarge(let limit):
                return "文件太大（上限 \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))）"
            case .unreadable(let name): return "无法读取「\(name)」"
            case .conversationDeleted: return "对话已删除"
            }
        }
    }

    /// Largest file kept, attached or exported.
    static let maxBytes = 10 * 1024 * 1024

    let root: URL
    private let lock = NSLock()
    private var deletedConversations = Set<UUID>()

    init(root: URL? = nil) {
        if let root {
            self.root = root
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.root = support.appendingPathComponent("Assistant/Files", isDirectory: true)
        }
    }

    // MARK: - Locations

    func folder(for conversation: UUID) -> URL {
        root.appendingPathComponent(conversation.uuidString, isDirectory: true)
    }

    func url(for file: AssistantFile, in conversation: UUID) -> URL {
        folder(for: conversation)
            .appendingPathComponent(file.id.uuidString, isDirectory: true)
            .appendingPathComponent(file.name)
    }

    private func extractedTextURL(for file: AssistantFile, in conversation: UUID) -> URL {
        folder(for: conversation)
            .appendingPathComponent(file.id.uuidString, isDirectory: true)
            .appendingPathComponent(".content.txt")
    }

    // MARK: - Writing

    /// Stores `data` as a new file. `extractedText` is what the model reads of a PDF.
    func save(_ data: Data, name: String, kind: AssistantFile.Kind, mimeType: String,
              extractedText: String? = nil, in conversation: UUID) throws -> AssistantFile {
        guard data.count <= Self.maxBytes else { throw StoreError.tooLarge(limit: Self.maxBytes) }
        let textLength: Int?
        switch kind {
        case .image: textLength = nil
        case .text: textLength = Self.decodeText(data)?.count
        case .pdf: textLength = extractedText?.count
        }
        let file = AssistantFile(name: Self.sanitizedName(name), kind: kind, mimeType: mimeType,
                                 byteCount: data.count, textLength: textLength)
        let url = url(for: file, in: conversation)
        lock.lock()
        defer { lock.unlock() }
        guard !deletedConversations.contains(conversation) else { throw StoreError.conversationDeleted }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if kind == .pdf, let extractedText {
            try Data(extractedText.utf8).write(to: extractedTextURL(for: file, in: conversation), options: .atomic)
        }
        return file
    }

    func remove(_ file: AssistantFile, in conversation: UUID) {
        try? FileManager.default.removeItem(at: url(for: file, in: conversation).deletingLastPathComponent())
    }

    func removeAll(in conversation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        // An export may still be finishing after its turn has been cancelled.
        deletedConversations.insert(conversation)
        try? FileManager.default.removeItem(at: folder(for: conversation))
    }

    // MARK: - Reading

    /// The text the model reads: a text file's contents, or a PDF's extracted text.
    func text(of file: AssistantFile, in conversation: UUID) -> String? {
        switch file.kind {
        case .image:
            return nil
        case .text:
            return (try? Data(contentsOf: url(for: file, in: conversation))).flatMap(Self.decodeText)
        case .pdf:
            return (try? Data(contentsOf: extractedTextURL(for: file, in: conversation)))
                .map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// What `file` contributes to a request; `nil` when its bytes are gone.
    func content(of file: AssistantFile, in conversation: UUID) -> LLMAttachmentContent? {
        switch file.kind {
        case .image:
            guard let data = try? Data(contentsOf: url(for: file, in: conversation)) else { return nil }
            return .image(mediaType: file.mimeType, base64: data.base64EncodedString())
        case .text, .pdf:
            return text(of: file, in: conversation).map { .text($0) }
        }
    }

    // MARK: - Helpers

    /// Text in the encodings people's files come in: UTF-8 (with or without a byte
    /// order mark), UTF-16 with one, or GB18030 (which covers GBK and GB2312). `nil`
    /// for binary data.
    static func decodeText(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        // NUL bytes do not occur in text files in these encodings.
        if data.prefix(8192).contains(0) { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: data, encoding: String.Encoding(rawValue: gb18030))
    }

    /// A name that is safe as one path component and still reads like the original.
    static func sanitizedName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for character in ["/", "\\", ":", "\0", "\n", "\r"] {
            name = name.replacingOccurrences(of: character, with: "_")
        }
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "file" }
        if name.count > 100 {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let keep = ext.isEmpty || ext.count > 10 ? 100 : 100 - ext.count - 1
            name = String(stem.prefix(keep)) + (ext.isEmpty || ext.count > 10 ? "" : ".\(ext)")
        }
        return name
    }

    /// The MIME type for a file name, for text files the assistant writes.
    static func mimeType(forTextFile name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "json": return "application/json"
        case "js", "mjs": return "text/javascript"
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "html", "htm": return "text/html"
        case "xml", "plist": return "application/xml"
        case "yaml", "yml": return "application/yaml"
        default: return "text/plain"
        }
    }
}
