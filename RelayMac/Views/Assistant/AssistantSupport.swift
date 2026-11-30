//
//  AssistantSupport.swift
//  RelayMac
//
//  What the AI 助手 page, the run detail's ⌘J panel, the quick panel and the
//  menus share around the one `AssistantViewModel` in `AppServices`: the page's
//  unsent draft, which conversation belongs to which run, the hand-off from
//  other places ("问 AI：…"), and the values pages publish for the menu bar.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The page's composer state, kept outside the view so a question handed over
/// from the quick panel lands in it and a draft survives switching pages.
@MainActor
final class AssistantPageState: ObservableObject {
    @Published var draft = ""
    /// Bumped to move keyboard focus into the page's composer.
    @Published private(set) var focusToken = 0

    func focusComposer() { focusToken += 1 }

    /// The run detail's AI 助手 panel (⌘J). Stays open while moving between runs.
    @Published var runPanelShown = false
}

// MARK: - Runs and their conversations

/// Which conversation the run detail's panel holds for each run. A run's first
/// question starts a conversation for it (with the run attached); reopening the
/// run shows that conversation again.
@MainActor
final class RunConversations {
    static let shared = RunConversations()

    private static let storageKey = "assistant.runConversations"
    private static let limit = 200

    /// Run id → conversation id, both as UUID strings; oldest links are dropped first.
    private var links: [String: String]
    private var order: [String]
    /// Empty conversations opened for a run, not saved until their first message.
    private var fresh: [UUID: UUID] = [:]

    private init() {
        let stored = UserDefaults.standard.array(forKey: Self.storageKey) as? [[String]] ?? []
        let pairs = stored.filter { $0.count == 2 }
        links = Dictionary(pairs.map { ($0[0], $0[1]) }, uniquingKeysWith: { _, last in last })
        order = pairs.map { $0[0] }
    }

    /// The conversation the run's first question started.
    func linked(_ run: UUID) -> UUID? {
        links[run.uuidString].flatMap(UUID.init(uuidString:))
    }

    /// The empty conversation opened for the run, if it is still the one shown.
    func fresh(_ run: UUID) -> UUID? {
        fresh[run]
    }

    /// An empty conversation now shown for `run` (and no longer for any other run).
    func markFresh(_ conversation: UUID, for run: UUID) {
        fresh = fresh.filter { $0.value != conversation }
        fresh[run] = conversation
    }

    func link(_ conversation: UUID, to run: UUID) {
        fresh[run] = nil
        let key = run.uuidString
        links[key] = conversation.uuidString
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > Self.limit {
            for old in order.prefix(order.count - Self.limit) { links[old] = nil }
            order.removeFirst(order.count - Self.limit)
        }
        UserDefaults.standard.set(order.compactMap { key in links[key].map { [key, $0] } }, forKey: Self.storageKey)
    }

    /// The run a conversation was started for.
    func run(for conversation: UUID) -> UUID? {
        links.first { $0.value == conversation.uuidString }.flatMap { UUID(uuidString: $0.key) }
    }
}

// MARK: - Hand-off

@MainActor
enum AssistantActions {
    /// "问 AI：「…」" from the quick panel (and the 询问 AI 助手 hotkey): asks in a new
    /// conversation on the AI 助手 page. Without a model, or while another answer is
    /// still coming, the question waits in the page's composer instead.
    static func ask(_ question: String) {
        let services = AppServices.shared
        let assistant = services.assistant
        services.showMainWindow()
        services.nav.go(.assistant)
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            services.assistantPage.focusComposer()
            return
        }
        guard AssistantSettings.shared.isConfigured, !assistant.isRunning else {
            services.assistantPage.draft = text
            services.assistantPage.focusComposer()
            if assistant.isRunning {
                services.toast.showToast(message: "AI 助手还在回答上一个问题，你的问题已放进输入框")
            }
            return
        }
        if !assistant.conversation.messages.isEmpty { assistant.newConversation() }
        assistant.send(text)
    }

    /// Settings › AI 助手, from views that have no `openSettings` (AppKit callers).
    static func showSettings() {
        UserDefaults.standard.set(SettingsPane.assistant.rawValue, forKey: SettingsPane.storageKey)
        NSApp.activate()
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
        else { return }
        menu.performActionForItem(at: index)
    }

    /// Picks files for the next message (文件 › 添加文件…, ⇧⌘A).
    static func chooseFiles(for assistant: AssistantViewModel, toast: ToastManager) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "选择要发给 AI 助手的图片、PDF 或文本文件（脚本、JSON、日志等）"
        panel.prompt = "添加"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            let urls = panel.urls
            Task { @MainActor in report(await assistant.attachFiles(urls), toast: toast) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    /// Files dropped or pasted: file URLs as they are, bare image data (a copied
    /// screenshot, an image dragged out of a browser) through a temporary file.
    static func attach(_ providers: [NSItemProvider], to assistant: AssistantViewModel, toast: ToastManager) {
        Task { @MainActor in
            var urls: [URL] = []
            var temporary: [URL] = []
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   let url = await loadFileURL(provider) {
                    urls.append(url)
                } else if let url = await saveImage(provider) {
                    urls.append(url)
                    temporary.append(url.deletingLastPathComponent())
                }
            }
            let errors = urls.isEmpty ? ["只能添加图片、PDF 或文本文件"] : await assistant.attachFiles(urls)
            for folder in temporary { try? FileManager.default.removeItem(at: folder) }
            report(errors, toast: toast)
        }
    }

    static func report(_ errors: [String], toast: ToastManager) {
        guard !errors.isEmpty else { return }
        toast.showToast(message: errors.joined(separator: "\n"), duration: 3)
    }

    private static func saveImage(_ provider: NSItemProvider) async -> URL? {
        guard let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: { $0.conforms(to: .image) })
        else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        guard let data else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(provider.suggestedName ?? "图片")
            .appendingPathExtension(type.preferredFilenameExtension ?? "png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private static func loadFileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }
}

// MARK: - Menu bar

/// A visible composer: 文件 › 添加文件… (⇧⌘A) adds to it.
struct AssistantComposerContext {
    var attachFiles: () -> Void
}

/// The run detail's AI 助手 panel: 显示 › AI 助手 (⌘J) shows and hides it.
/// Elsewhere ⌘J opens the AI 助手 page.
struct AssistantPanelContext {
    var isShown: Bool
    var toggle: () -> Void
}

extension FocusedValues {
    @Entry var assistantComposer: AssistantComposerContext?
    @Entry var assistantPanel: AssistantPanelContext?
}
