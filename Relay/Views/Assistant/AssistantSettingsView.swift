//
//  AssistantSettingsView.swift
//  Relay
//
//  Assistant configuration: protocol, API address and key, model, and options.
//  Edits a draft; nothing is stored until 保存.
//

import SwiftUI

struct AssistantSettingsView: View {
    /// Pushed inside an existing navigation stack (from Profile) rather than a sheet.
    var embedded = false

    @ObservedObject private var settings = AssistantSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var config = AssistantConfig()
    @State private var keys: [AssistantProfileKind: String] = [:]
    @State private var maxTokensText = ""
    @State private var loaded = false
    @State private var revealKey = false
    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var modelError: String?
    @State private var showModelPicker = false
    @State private var test: TestState = .idle
    @State private var backgroundMode: AssistantBackgroundMode = .standard
    @State private var pushOrigin = ""
    @State private var pushToken = ""
    @State private var pushSaveError = false

    private enum TestState: Equatable {
        case idle
        case running
        case succeeded(String)
        case failed(String)
    }

    var body: some View {
        if embedded {
            form
        } else {
            neboxNavigationContainer {
                form
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { dismiss() }
                        }
                    }
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                ForEach(AssistantAPIStyle.allCases) { style in
                    AssistantStyleRow(style: style, isSelected: config.style == style) {
                        config.style = style
                    }
                }
            } header: {
                Text("接口协议")
            }

            Section {
                HStack {
                    Text("地址")
                    TextField(profileKind.defaultBaseURL, text: baseURL)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("assistant.baseURL")
                }
                HStack {
                    Text("API Key")
                    Group {
                        if revealKey {
                            TextField("必填", text: apiKey)
                        } else {
                            SecureField("必填", text: apiKey)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("assistant.apiKey")
                    Button { revealKey.toggle() } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("连接")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(endpointPreview)
                    Text(profileKind == .openAI
                         ? "OpenAI 两种协议共用这组地址和 Key。只填域名时会自动补上 /v1；也可以直接填写完整的接口地址。"
                         : "填写 Anthropic API 的根地址，会自动补上 /v1/messages。")
                    Text("API Key 只保存在本机钥匙串。助手读取的 BoxJS 数据会发送给这里配置的模型服务。")
                }
            }

            Section {
                HStack {
                    TextField(profileKind == .anthropic ? AssistantProfileKind.anthropic.defaultModel : "模型 ID，如 gpt-4o、deepseek-chat", text: model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("assistant.model")
                    Button(action: fetchModels) {
                        if loadingModels {
                            ProgressView()
                        } else {
                            Label("获取列表", systemImage: "list.bullet")
                                .labelStyle(.iconOnly)
                        }
                    }
                    .disabled(loadingModels || currentKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("获取模型列表")
                }
            } header: {
                Text("模型")
            } footer: {
                if let modelError {
                    Text(modelError).foregroundColor(.accentRed)
                } else {
                    Text("点右侧按钮可从服务端获取可用模型列表。")
                }
            }

            Section {
                HStack {
                    Text("最大输出 Token")
                    TextField(config.style == .anthropic ? "\(LLMEndpoint.defaultAnthropicMaxTokens)" : "服务端默认", text: $maxTokensText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                if config.style != .openAIChat {
                    Toggle("显示思考过程", isOn: $config.showThinking)
                }
                if config.style == .anthropic {
                    HStack {
                        Text("anthropic-version")
                        TextField(LLMEndpoint.defaultAnthropicVersion, text: $config.anthropicVersion)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            } header: {
                Text("高级")
            } footer: {
                Text(advancedFooter)
            }

            backgroundSection

            Section {
                NavigationLink(destination: AssistantPermissionsView()) {
                    HStack {
                        Text("工具权限")
                        Spacer()
                        Text(permissionSummary)
                            .foregroundColor(.secondary)
                    }
                }
                .accessibilityIdentifier("assistant.permissions")
            } footer: {
                Text("助手写入数据、修改设置、运行脚本等操作前是否先请你确认。")
            }

            Section {
                TextEditor(text: $config.customInstructions)
                    .frame(minHeight: 90)
                    .font(.system(size: 14))
            } header: {
                Text("自定义指令")
            } footer: {
                Text("附加在系统提示词末尾，例如「回答尽量简短」「默认使用 Loon 的写法」。")
            }

            Section {
                Button(action: runTest) {
                    HStack {
                        Text("测试连接")
                        Spacer()
                        switch test {
                        case .idle: EmptyView()
                        case .running: ProgressView()
                        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        case .failed: Image(systemName: "xmark.circle.fill").foregroundColor(.accentRed)
                        }
                    }
                }
                .disabled(test == .running || !draftIsComplete)
            } footer: {
                switch test {
                case .succeeded(let text): Text(text)
                case .failed(let text): Text(text).foregroundColor(.accentRed)
                default: EmptyView()
                }
            }
        }
        .neboxDismissKeyboardOnScroll()
        .navigationTitle("AI 助手设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .font(.system(size: 16, weight: .semibold))
                    .disabled(showsPushSettings && !validPushDraft)
            }
        }
        .onAppear(perform: loadDraft)
        .onChange(of: config.style) { _ in
            test = .idle
            modelError = nil
            models = []
        }
        .sheet(isPresented: $showModelPicker) {
            AssistantModelPicker(models: models, selection: model)
        }
        .alert("无法保存实况窗令牌", isPresented: $pushSaveError) {
            Button("好", role: .cancel) {}
        }
    }

    private var backgroundSection: some View {
        Section {
            if config.style == .openAIResponses {
                Toggle("允许模型服务在后台生成", isOn: $config.continuesInBackground)
                    .accessibilityIdentifier("assistant.background")
            }
            if #available(iOS 16.2, *) {
                Picker("后台模式", selection: $backgroundMode) {
                    Text("普通实况窗").tag(AssistantBackgroundMode.standard)
                    if #available(iOS 26.0, *) {
                        Text("系统持续处理").tag(AssistantBackgroundMode.continued)
                    }
                    Text("不显示实况窗").tag(AssistantBackgroundMode.hidden)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("assistant.backgroundMode")
            } else {
                Label("后台继续对话", systemImage: "bubble.left.and.bubble.right")
            }
            if showsPushSettings {
                TextField("实况窗推送服务地址（可选）", text: $pushOrigin)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("实况窗推送令牌", text: $pushToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } footer: {
            switch backgroundMode {
            case .standard:
                Text("在锁屏上显示进度，不发送展开提醒。iOS 也可能在灵动岛显示状态。本机后台运行时间有限。")
            case .continued:
                Text("向 iOS 申请更长的后台运行时间。系统会显示任务进度，切到后台时可能展开灵动岛。")
            case .hidden:
                Text("本机在系统允许的时间内继续处理对话，不显示实况窗或灵动岛。")
            }
            Text("写入和授权操作会等你回来。模式从下一轮对话生效。")
            if showsPushSettings && !validPushDraft {
                Text("填写 HTTPS 服务域名和令牌，或清空这两项。")
                    .foregroundStyle(Color.accentRed)
            } else if config.style == .openAIResponses {
                Text("支持后台生成的 Responses 服务可临时保存回复，方便重新打开后接收。")
                if showsPushSettings {
                    Text("填写推送配置可远程更新实况窗。")
                }
            }
        }
    }

    private var showsPushSettings: Bool {
        backgroundMode == .standard && config.style == .openAIResponses && config.continuesInBackground
    }

    private var validPushDraft: Bool {
        let empty = pushOrigin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pushToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return empty || AssistantActivityPushConfiguration(origin: pushOrigin, token: pushToken) != nil
    }

    // MARK: - Draft

    private var profileKind: AssistantProfileKind { config.style.profileKind }

    private var baseURL: Binding<String> {
        Binding(
            get: { config.profile(profileKind).baseURL },
            set: { value in
                var profile = config.profile(profileKind)
                profile.baseURL = value
                config.setProfile(profile, for: profileKind)
            }
        )
    }

    private var model: Binding<String> {
        Binding(
            get: { config.profile(profileKind).model },
            set: { value in
                var profile = config.profile(profileKind)
                profile.model = value
                config.setProfile(profile, for: profileKind)
            }
        )
    }

    private var apiKey: Binding<String> {
        Binding(get: { keys[profileKind] ?? "" }, set: { keys[profileKind] = $0 })
    }

    private var currentKey: String { keys[profileKind] ?? "" }

    private var draftConfig: AssistantConfig {
        var copy = config
        let digits = maxTokensText.filter(\.isNumber)
        copy.maxOutputTokens = Int(digits).flatMap { $0 > 0 ? $0 : nil }
        return copy
    }

    private var draftEndpoint: LLMEndpoint {
        draftConfig.endpoint(apiKey: currentKey)
    }

    private var draftIsComplete: Bool {
        !draftEndpoint.apiKey.isEmpty && !draftEndpoint.model.isEmpty
    }

    private var endpointPreview: String {
        do {
            let url = try LLMURL.resolve(base: config.profile(profileKind).baseURL, style: config.style, target: .generate)
            return "请求地址：\(url.absoluteString)"
        } catch {
            return "地址格式不正确"
        }
    }

    private var permissionSummary: String {
        let values = settings.toolPermissions.values.map(\.permission)
        let allowed = values.filter { $0 == .allow }.count
        let denied = values.filter { $0 == .deny }.count
        var parts: [String] = []
        if allowed > 0 { parts.append("\(allowed) 项总是允许") }
        if denied > 0 { parts.append("\(denied) 项总是拒绝") }
        return parts.isEmpty ? "每次询问" : parts.joined(separator: "，")
    }

    private var advancedFooter: String {
        var lines: [String] = []
        switch config.style {
        case .anthropic:
            lines.append("最大输出 Token 是 Anthropic 的必填项，第三方兼容服务上限较低时请调小。")
            lines.append("显示思考过程会请求模型返回思考摘要（thinking: adaptive），部分兼容服务不支持。")
        case .openAIResponses:
            lines.append("显示思考过程会请求推理摘要（reasoning.summary），仅推理模型支持。")
        case .openAIChat:
            lines.append("服务端返回 reasoning_content 时（如 DeepSeek）会自动显示思考过程。")
        }
        return lines.joined(separator: "\n")
    }

    private func loadDraft() {
        guard !loaded else { return }
        loaded = true
        config = settings.config
        keys = settings.apiKeys
        maxTokensText = settings.config.maxOutputTokens.map(String.init) ?? ""
        backgroundMode = settings.backgroundMode
        pushOrigin = settings.activityPushOrigin
        pushToken = settings.activityPushToken
    }

    private func save() {
        if showsPushSettings, !settings.saveActivityPush(origin: pushOrigin, token: pushToken) {
            pushSaveError = true
            return
        }
        settings.backgroundMode = backgroundMode
        if backgroundMode == .hidden {
            AssistantLiveActivity.shared.endOrphans(keeping: [])
        }
        settings.save(draftConfig, apiKeys: keys)
        dismiss()
    }

    // MARK: - Network

    private func fetchModels() {
        let endpoint = draftEndpoint
        loadingModels = true
        modelError = nil
        Task {
            do {
                let list = try await LLMTransport.listModels(endpoint)
                models = list
                if list.isEmpty {
                    modelError = "服务端没有返回模型"
                } else {
                    showModelPicker = true
                }
            } catch {
                modelError = "获取失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            loadingModels = false
        }
    }

    private func runTest() {
        let endpoint = draftEndpoint
        test = .running
        Task {
            let started = Date()
            var reply = ""
            do {
                let request = LLMRequest(endpoint: endpoint, system: "", messages: [.user("Reply with exactly: OK")], tools: [])
                for try await event in LLMClient.stream(request) {
                    if case .textDelta(let text) = event { reply += text }
                }
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                let preview = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                test = .succeeded("连接成功（\(ms) ms）\(preview.isEmpty ? "" : "：\(preview.prefix(40))")")
            } catch {
                test = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }
}

// MARK: - Protocol row

private struct AssistantStyleRow: View {
    let style: AssistantAPIStyle
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title)
                        .foregroundColor(.textPrimary)
                    Text(style.subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assistant.style.\(style.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Model picker

private struct AssistantModelPicker: View {
    let models: [String]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [String] {
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        return trimmed.isEmpty ? models : models.filter { $0.lowercased().contains(trimmed) }
    }

    var body: some View {
        neboxNavigationContainer {
            List(filtered, id: \.self) { model in
                Button {
                    selection = model
                    dismiss()
                } label: {
                    HStack {
                        Text(model)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundColor(.textPrimary)
                        Spacer()
                        if model == selection {
                            Image(systemName: "checkmark").foregroundColor(.accentColor)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索模型")
            .navigationTitle("选择模型（\(models.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
