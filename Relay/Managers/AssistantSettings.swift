//
//  AssistantSettings.swift
//  Relay
//
//  Persisted assistant configuration. API keys live in the Keychain; everything else
//  in UserDefaults.
//

import Combine
import Foundation

/// Base URL and model for one profile (OpenAI-compatible or Anthropic).
struct AssistantProfile: Codable, Equatable {
    var baseURL: String
    var model: String
}

struct AssistantConfig: Codable, Equatable {
    var style: AssistantAPIStyle = .openAIChat
    var openAI = AssistantProfile(baseURL: "", model: AssistantProfileKind.openAI.defaultModel)
    var anthropic = AssistantProfile(baseURL: "", model: AssistantProfileKind.anthropic.defaultModel)
    var maxOutputTokens: Int?
    var showThinking = false
    var continuesInBackground = false
    var customInstructions = ""
    var anthropicVersion = LLMEndpoint.defaultAnthropicVersion

    init() {}

    // Every field optional on decode, so a setting added later never discards the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AssistantConfig()
        style = (try? c.decodeIfPresent(AssistantAPIStyle.self, forKey: .style)) ?? fallback.style
        openAI = (try? c.decodeIfPresent(AssistantProfile.self, forKey: .openAI)) ?? fallback.openAI
        anthropic = (try? c.decodeIfPresent(AssistantProfile.self, forKey: .anthropic)) ?? fallback.anthropic
        maxOutputTokens = try? c.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        showThinking = (try? c.decodeIfPresent(Bool.self, forKey: .showThinking)) ?? fallback.showThinking
        continuesInBackground = (try? c.decodeIfPresent(Bool.self, forKey: .continuesInBackground)) ?? false
        customInstructions = (try? c.decodeIfPresent(String.self, forKey: .customInstructions)) ?? ""
        anthropicVersion = (try? c.decodeIfPresent(String.self, forKey: .anthropicVersion)) ?? fallback.anthropicVersion
    }

    func profile(_ kind: AssistantProfileKind) -> AssistantProfile {
        kind == .openAI ? openAI : anthropic
    }

    mutating func setProfile(_ profile: AssistantProfile, for kind: AssistantProfileKind) {
        if kind == .openAI { openAI = profile } else { anthropic = profile }
    }

    func endpoint(apiKey: String) -> LLMEndpoint {
        let profile = profile(style.profileKind)
        let version = anthropicVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        return LLMEndpoint(
            style: style,
            baseURL: profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: profile.model.trimmingCharacters(in: .whitespacesAndNewlines),
            maxOutputTokens: maxOutputTokens.flatMap { $0 > 0 ? $0 : nil },
            showThinking: showThinking,
            anthropicVersion: version.isEmpty ? LLMEndpoint.defaultAnthropicVersion : version
        )
    }
}

/// What happens when the assistant calls a tool that changes data or runs code.
enum AssistantToolPermission: String, Codable, CaseIterable, Identifiable {
    case ask
    case allow
    case deny

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return "每次询问"
        case .allow: return "总是允许"
        case .deny: return "总是拒绝"
        }
    }
}

/// A standing decision for one tool, and when it was made.
struct AssistantToolGrant: Codable, Equatable {
    var permission: AssistantToolPermission
    var date: Date
}

final class AssistantSettings: ObservableObject {
    static let shared = AssistantSettings()

    private static let defaultsKey = "assistant.config.v1"
    private static let permissionsKey = "assistant.toolPermissions.v1"

    @Published private(set) var config: AssistantConfig
    @Published private(set) var apiKeys: [AssistantProfileKind: String]
    /// Tools set to always allow or always deny, by name. Any other tool that needs
    /// approval asks each time. Kept apart from `config`: it changes from the chat and
    /// takes effect at once, while `config` is edited as a draft.
    @Published private(set) var toolPermissions: [String: AssistantToolGrant]

    /// DEBUG `-RelayAssistantKey <key>`: every profile uses this key for the launch and
    /// the Keychain is neither read nor written (runs against Tools/E2E's scripted model).
    private let launchKey: String?

    private init() {
        let configData = UserDefaults.standard.data(forKey: Self.defaultsKey)
        if let configData, let stored = try? JSONDecoder().decode(AssistantConfig.self, from: configData) {
            config = stored
        } else {
            config = AssistantConfig()
        }
        #if DEBUG
        launchKey = UserDefaults.standard.string(forKey: "RelayAssistantKey")
        #else
        launchKey = nil
        #endif
        var keys: [AssistantProfileKind: String] = [:]
        for kind in AssistantProfileKind.allCases {
            keys[kind] = launchKey ?? KeychainStore.string(for: Self.keychainAccount(kind)) ?? ""
        }
        apiKeys = keys

        if let data = UserDefaults.standard.data(forKey: Self.permissionsKey),
           let stored = try? JSONDecoder().decode([String: AssistantToolGrant].self, from: data) {
            toolPermissions = stored
        } else {
            toolPermissions = [:]
            // The single "写操作无需确认" switch this replaces becomes "always allow" for each tool.
            struct Legacy: Decodable { var autoApproveWrites: Bool? }
            if let configData, (try? JSONDecoder().decode(Legacy.self, from: configData))?.autoApproveWrites == true {
                let now = Date()
                for tool in AssistantToolbox.approvalToolNames {
                    toolPermissions[tool] = AssistantToolGrant(permission: .allow, date: now)
                }
                savePermissions()
            }
        }
    }

    private static func keychainAccount(_ kind: AssistantProfileKind) -> String {
        "apiKey.\(kind.rawValue)"
    }

    /// The keychain accounts holding API keys.
    static var keychainAccounts: [String] { AssistantProfileKind.allCases.map(keychainAccount) }

    /// Re-reads the API keys, e.g. after iCloud Keychain brought one from another device.
    func reloadAPIKeys() {
        guard launchKey == nil else { return }
        var keys: [AssistantProfileKind: String] = [:]
        for kind in AssistantProfileKind.allCases {
            keys[kind] = KeychainStore.string(for: Self.keychainAccount(kind)) ?? ""
        }
        if keys != apiKeys { apiKeys = keys }
    }

    func apiKey(for kind: AssistantProfileKind) -> String {
        apiKeys[kind] ?? ""
    }

    /// The endpoint requests go to, or `nil` while a key or model is missing.
    var endpoint: LLMEndpoint? {
        let endpoint = config.endpoint(apiKey: apiKey(for: config.style.profileKind))
        guard !endpoint.apiKey.isEmpty, !endpoint.model.isEmpty else { return nil }
        return endpoint
    }

    var isConfigured: Bool { endpoint != nil }

    #if os(iOS)
    private static let backgroundModeKey = "assistant.background.mode"
    private static let activityPushOriginKey = "assistant.activityPush.origin"
    private static let activityPushTokenAccount = "assistant.activityPush.token"

    var backgroundMode: AssistantBackgroundMode {
        get {
            guard #available(iOS 16.2, *) else { return .hidden }
            let value = UserDefaults.standard.string(forKey: Self.backgroundModeKey)
            let mode = value.flatMap(AssistantBackgroundMode.init(rawValue:)) ?? .standard
            if #available(iOS 26.0, *) { return mode }
            return mode == .continued ? .standard : mode
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.backgroundModeKey) }
    }

    var activityPushOrigin: String { UserDefaults.standard.string(forKey: Self.activityPushOriginKey) ?? "" }
    var activityPushToken: String { KeychainStore.deviceString(for: Self.activityPushTokenAccount) ?? "" }

    var activityPushConfiguration: AssistantActivityPushConfiguration? {
        AssistantActivityPushConfiguration(origin: activityPushOrigin, token: activityPushToken)
    }

    @discardableResult
    func saveActivityPush(origin: String, token: String) -> Bool {
        let origin = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard origin != activityPushOrigin || token != activityPushToken else { return true }
        if token != activityPushToken {
            guard KeychainStore.setDeviceString(token, for: Self.activityPushTokenAccount) else { return false }
        }
        UserDefaults.standard.set(origin, forKey: Self.activityPushOriginKey)
        return true
    }
    #endif

    func save(_ config: AssistantConfig, apiKeys: [AssistantProfileKind: String]) {
        self.config = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
        for (kind, key) in apiKeys where key != self.apiKeys[kind] {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if launchKey == nil { KeychainStore.set(trimmed, for: Self.keychainAccount(kind)) }
            self.apiKeys[kind] = trimmed
        }
    }

    /// Lighter update for in-chat toggles.
    func update(_ change: (inout AssistantConfig) -> Void) {
        var copy = config
        change(&copy)
        save(copy, apiKeys: apiKeys)
    }

    // MARK: - Tool permissions

    func permission(for tool: String) -> AssistantToolPermission {
        toolPermissions[tool]?.permission ?? .ask
    }

    func setPermission(_ permission: AssistantToolPermission, for tool: String) {
        guard permission != self.permission(for: tool) else { return }
        toolPermissions[tool] = permission == .ask ? nil : AssistantToolGrant(permission: permission, date: Date())
        savePermissions()
    }

    /// Every tool back to asking each time.
    func resetPermissions() {
        toolPermissions = [:]
        savePermissions()
    }

    // MARK: - iCloud

    /// Another device's configuration, synced through iCloud. API keys are not part of it.
    func applySynced(config: AssistantConfig) {
        guard config != self.config else { return }
        self.config = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    func applySynced(permissions: [String: AssistantToolGrant]) {
        guard permissions != toolPermissions else { return }
        toolPermissions = permissions
        savePermissions()
    }

    private func savePermissions() {
        if let data = try? JSONEncoder().encode(toolPermissions) {
            UserDefaults.standard.set(data, forKey: Self.permissionsKey)
        }
    }
}
