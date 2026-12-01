//
//  AssistantSettingsPane.swift
//  RelayMac
//
//  Settings › AI 助手: protocol, address, API key and model, the advanced
//  options, which writes ask first (工具权限) and custom instructions. Edits a
//  draft of `AssistantSettings`; 保存 stores it (keys in the Keychain). Tool
//  permissions apply at once, as they do from the chat's 总是允许.
//

import SwiftUI

struct AssistantSettingsPane: View {
    @ObservedObject private var settings = AssistantSettings.shared

    @State private var config = AssistantConfig()
    @State private var keys: [AssistantProfileKind: String] = [:]
    @State private var maxTokensText = ""
    @State private var loaded = false
    @State private var revealKey = false
    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var modelError: String?
    @State private var showModels = false
    @State private var test: TestState = .idle

    private enum TestState: Equatable {
        case idle
        case running
        case succeeded(String)
        case failed(String)
    }

    var body: some View {
        Form {
            connection
            model
            advanced
            permissions
            instructions
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .onAppear(perform: loadDraft)
        .onChange(of: config.style) { _, _ in
            test = .idle
            modelError = nil
            models = []
        }
    }

    // MARK: Sections

    private var connection: some View {
        Section {
            Picker("协议", selection: $config.style) {
                ForEach(AssistantAPIStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .tint(nil)  // neutral; the theme tint is for switches and primary buttons
            TextField("地址", text: baseURL, prompt: Text(profileKind.defaultBaseURL))
                .focusEffectDisabled()
                .font(.body.monospaced())
                .autocorrectionDisabled()
            LabeledContent("API Key") {
                HStack(spacing: 6) {
                    Group {
                        if revealKey {
                            TextField("API Key", text: apiKey, prompt: Text("必填"))
                                .focusEffectDisabled()
                        } else {
                            SecureField("API Key", text: apiKey, prompt: Text("必填"))
                                .focusEffectDisabled()
                        }
                    }
                    .labelsHidden()
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(revealKey ? "隐藏 API Key" : "显示 API Key")
                }
            }
        } header: {
            Text("连接")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(config.style.subtitle)
                Text(endpointPreview)
                    .textSelection(.enabled)
                Text(profileKind == .openAI
                     ? "OpenAI 的两种协议共用这组地址和 Key。只填域名时会自动补上 /v1，也可以直接填完整的接口地址。"
                     : "填写 Anthropic API 的根地址，会自动补上 /v1/messages。")
                Text("API Key 只保存在这台 Mac 的钥匙串里。助手读取的 BoxJS 数据会发给这里配置的模型服务。")
            }
            .foregroundStyle(.secondary)
        }
    }

    private var model: some View {
        Section {
            LabeledContent("模型") {
                HStack(spacing: 6) {
                    TextField("模型", text: modelBinding,
                              prompt: Text(profileKind == .anthropic ? AssistantProfileKind.anthropic.defaultModel : "如 gpt-4o、deepseek-chat"))
                        .focusEffectDisabled()
                        .labelsHidden()
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                    Button {
                        fetchModels()
                    } label: {
                        if loadingModels {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("获取列表…")
                        }
                    }
                    .tint(nil)
                    .disabled(loadingModels || currentKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("从服务端读取可用的模型")
                    .popover(isPresented: $showModels, arrowEdge: .bottom) {
                        AssistantModelList(models: models, selection: modelBinding) { showModels = false }
                    }
                }
            }
        } header: {
            Text("模型")
        } footer: {
            if let modelError {
                Text(modelError).foregroundStyle(RunColors.errorText)
            }
        }
    }

    private var advanced: some View {
        Section {
            TextField("最大输出 Token", text: $maxTokensText,
                      prompt: Text(config.style == .anthropic ? "\(LLMEndpoint.defaultAnthropicMaxTokens)" : "服务端默认"))
                .focusEffectDisabled()
                .monospacedDigit()
            if config.style != .openAIChat {
                Toggle("显示思考过程", isOn: $config.showThinking)
                    .toggleStyle(.switch)
            }
            if config.style == .anthropic {
                TextField("anthropic-version", text: $config.anthropicVersion, prompt: Text(LLMEndpoint.defaultAnthropicVersion))
                    .focusEffectDisabled()
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
            }
        } header: {
            Text("高级")
        } footer: {
            Text(advancedFooter).foregroundStyle(.secondary)
        }
    }

    private var permissions: some View {
        Section {
            ForEach(AssistantToolbox.approvalToolNames, id: \.self) { tool in
                let info = AssistantToolbox.info(for: tool)
                Picker(selection: Binding(
                    get: { settings.permission(for: tool) },
                    set: { settings.setPermission($0, for: tool) }
                )) {
                    ForEach(AssistantToolPermission.allCases) { permission in
                        Text(permission.title).tag(permission)
                    }
                } label: {
                    Label {
                        Text(info.title)
                        Text(permissionSubtitle(tool))
                    } icon: {
                        Image(systemName: info.icon)
                            .foregroundStyle(.accentText)
                    }
                }
                .tint(nil)
            }
        } header: {
            HStack {
                Text("工具权限")
                Spacer()
                Button("全部恢复为每次询问") { settings.resetPermissions() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(settings.toolPermissions.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.accentText))
                    .font(.callout)
                    .disabled(settings.toolPermissions.isEmpty)
            }
        } footer: {
            Text("「每次询问」时，助手会先在对话里请你确认（↩ 允许一次，⌥↩ 总是允许，esc 拒绝）。「运行代码」执行的是助手自己写的脚本，建议保持每次询问。查看、搜索、读取数据，以及收藏、刷新订阅、创建备份、导出文件不需要确认。")
                .foregroundStyle(.secondary)
        }
    }

    private var instructions: some View {
        Section {
            TextEditor(text: $config.customInstructions)
                .focusEffectDisabled()
                .font(.body)
                .frame(minHeight: 72)
                .scrollContentBackground(.hidden)
        } header: {
            Text("自定义指令")
        } footer: {
            Text("附加在系统提示词末尾，例如「回答尽量简短」「默认使用 Loon 的写法」。")
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("测试连接", action: runTest)
                .tint(nil)
                .disabled(test == .running || !draftIsComplete)
                .help("用这组设置发一条很短的请求")
            switch test {
            case .idle:
                EmptyView()
            case .running:
                ProgressView().controlSize(.small)
            case .succeeded(let text):
                Label(text, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
            case .failed(let text):
                Label(text, systemImage: "xmark.circle.fill")
                    .foregroundStyle(RunColors.errorText)
                    .lineLimit(2)
                    .help(text)
            }
            Spacer(minLength: 8)
            Button("还原") { reloadDraft() }
                .tint(nil)
                .disabled(!hasChanges)
            Button("保存", action: save)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.rPrimary)
                .disabled(!hasChanges)
        }
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: Draft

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

    private var modelBinding: Binding<String> {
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

    private var draftEndpoint: LLMEndpoint { draftConfig.endpoint(apiKey: currentKey) }

    private var draftIsComplete: Bool {
        !draftEndpoint.apiKey.isEmpty && !draftEndpoint.model.isEmpty
    }

    private var hasChanges: Bool {
        loaded && (draftConfig != settings.config || keys.contains { settings.apiKey(for: $0.key) != $0.value })
    }

    private var endpointPreview: String {
        do {
            let url = try LLMURL.resolve(base: config.profile(profileKind).baseURL, style: config.style, target: .generate)
            return "请求地址：\(url.absoluteString)"
        } catch {
            return "地址格式不正确"
        }
    }

    private func permissionSubtitle(_ tool: String) -> String {
        var text = Self.purpose[tool] ?? tool
        if let grant = settings.toolPermissions[tool] {
            text += " · \(grant.date.relayDateTime) 设置"
        }
        return text
    }

    private static let purpose: [String: String] = [
        "save_data": "写入或清空 BoxJS 数据",
        "update_app_settings": "修改应用的设置项",
        "run_app_script": "运行应用自带的脚本",
        "run_script_code": "运行助手编写的 JavaScript",
        "add_subscription": "添加应用订阅",
        "apply_session": "切换到应用的某个会话",
    ]

    private var advancedFooter: String {
        switch config.style {
        case .anthropic:
            return "最大输出 Token 是 Anthropic 的必填项，第三方兼容服务上限较低时请调小。显示思考过程会请求模型返回思考摘要，部分兼容服务不支持。"
        case .openAIResponses:
            return "显示思考过程会请求推理摘要（reasoning.summary），仅推理模型支持。"
        case .openAIChat:
            return "服务端返回 reasoning_content 时（如 DeepSeek）会自动显示思考过程。"
        }
    }

    private func loadDraft() {
        guard !loaded else { return }
        reloadDraft()
        loaded = true
    }

    private func reloadDraft() {
        config = settings.config
        keys = settings.apiKeys
        maxTokensText = settings.config.maxOutputTokens.map(String.init) ?? ""
        test = .idle
    }

    private func save() {
        settings.save(draftConfig, apiKeys: keys)
        maxTokensText = settings.config.maxOutputTokens.map(String.init) ?? ""
        AppServices.shared.toast.showToast(message: "AI 助手设置已保存")
    }

    // MARK: Network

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
                    showModels = true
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

/// The models a service lists, filterable; picking one fills the field.
private struct AssistantModelList: View {
    let models: [String]
    @Binding var selection: String
    let dismiss: () -> Void
    @State private var query = ""

    private var filtered: [String] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return needle.isEmpty ? models : models.filter { $0.lowercased().contains(needle) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索 \(models.count) 个模型", text: $query)
                .focusEffectDisabled()
                .textFieldStyle(.roundedBorder)
                .padding(10)
            Divider()
            List(filtered, id: \.self) { model in
                Button {
                    selection = model
                    dismiss()
                } label: {
                    HStack {
                        Text(model)
                            .font(.body.monospaced())
                        Spacer()
                        if model == selection {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.accentText)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        .frame(width: 340, height: 360)
    }
}
