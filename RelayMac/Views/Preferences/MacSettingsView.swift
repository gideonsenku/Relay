//
//  MacSettingsView.swift
//  RelayMac
//
//  The Settings scene (⌘,): native panes with grouped forms — 通用, 外观,
//  AI 助手 (`AssistantSettingsPane`), BoxJS preferences and 键盘 (design board
//  "设置 · 键盘"). The board's iCloud pane is left out until iCloud reaches the Mac.
//

import AppKit
import SwiftUI

/// The panes, in toolbar order. The last one shown is remembered.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, assistant, boxjs, keyboard

    static let storageKey = "settings.pane"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .appearance: return "外观"
        case .assistant: return "AI 助手"
        case .boxjs: return "BoxJS"
        case .keyboard: return "键盘"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .assistant: return "sparkles"
        case .boxjs: return "shippingbox"
        case .keyboard: return "keyboard"
        }
    }
}

struct MacSettingsView: View {
    @AppStorage(SettingsPane.storageKey) private var pane = SettingsPane.general

    var body: some View {
        TabView(selection: $pane) {
            ForEach(SettingsPane.allCases) { pane in
                Tab(pane.title, systemImage: pane.systemImage, value: pane) {
                    content(for: pane)
                }
            }
        }
        .frame(width: 720)
    }

    @ViewBuilder
    private func content(for pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            GeneralSettingsPane().frame(minHeight: 360)
        case .appearance:
            AppearanceSettingsPane().frame(minHeight: 360)
        case .assistant:
            AssistantSettingsPane().frame(minHeight: 640)
        case .boxjs:
            BoxJSSettingsPane().frame(minHeight: 440)
        case .keyboard:
            KeyboardSettingsPane().frame(minHeight: 640)
        }
    }
}

// MARK: - 通用

private struct GeneralSettingsPane: View {
    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager

    /// Where the data comes from. Picking 这台 Mac switches at once; picking the proxy
    /// tool switches back to the last address, or waits for one to be entered.
    private enum Source: Hashable { case address, local }

    @State private var source = Source.address
    @AppStorage(ScriptNotifier.scriptsKey) private var notifyScripts = true
    @AppStorage(ScriptNotifier.failuresKey) private var notifyFailures = true
    @State private var draftURL = ""
    @State private var showResetConfirm = false

    var body: some View {
        Form {
            Section {
                Picker("数据来源", selection: $source) {
                    Text("代理工具里的 BoxJS").tag(Source.address)
                    Text("这台 Mac").tag(Source.local)
                }
                .pickerStyle(.segmented)
                .tint(nil)
                if source == .local {
                    LocalModeRows()
                } else {
                    addressRows
                }
            } header: {
                Text("BoxJS")
            } footer: {
                if source == .local {
                    Text("BoxJS 在 Relay 里运行，订阅、数据和脚本都只在这台 Mac 上。需要抓 Cookie 的脚本仍要在手机的代理工具里运行，抓到后可以导入过来。")
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Button("断开并清除地址…", role: .destructive) { showResetConfirm = true }
                            .disabled(!apiManager.isApiUrlSet() || apiManager.isLocal)
                        Spacer()
                        Button("保存", action: saveURL)
                            .keyboardShortcut(.defaultAction)
                            .disabled(draftURL.trimmingCharacters(in: .whitespaces).isEmpty
                                      || draftURL.trimmingCharacters(in: .whitespaces) == (apiManager.apiUrl ?? ""))
                    }
                }
            }

            if source == .local {
                LocalImportSection()
                Section {
                    Toggle("脚本发出的通知", isOn: $notifyScripts)
                    Toggle("定时任务失败时通知", isOn: $notifyFailures)
                } header: {
                    Text("通知")
                } footer: {
                    Text("本机运行的脚本用系统通知提醒；第一次有通知时 macOS 会问是否允许。点通知里的链接会用浏览器打开。")
                        .foregroundStyle(.secondary)
                }
            }

            Section("关于") {
                LabeledContent("版本", value: appVersion)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            source = apiManager.isLocal ? .local : .address
            draftURL = apiManager.isLocal ? (DataSource.previousAddress ?? "") : (apiManager.apiUrl ?? "")
        }
        .onChange(of: source) { _, source in
            switch source {
            case .local:
                DataSource.useLocal()
            case .address:
                guard apiManager.isLocal, let previous = DataSource.previousAddress else { return }
                draftURL = previous
                DataSource.useAddress(previous)
            }
        }
        .onChange(of: apiManager.isLocal) { _, isLocal in
            if isLocal { source = .local }
        }
        .confirmationDialog("断开 BoxJS？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("断开", role: .destructive) {
                apiManager.apiUrl = nil
                boxModel.reset()
                draftURL = ""
            }
        } message: {
            Text("会清除保存的地址，BoxJS 里的数据不受影响。")
        }
    }

    @ViewBuilder
    private var addressRows: some View {
        TextField("地址", text: $draftURL, prompt: Text(verbatim: "http://192.168.1.5:9999"))
            .focusEffectDisabled()
            .font(.body.monospaced())
            .onSubmit(saveURL)
        if !apiManager.isLocal {
            LabeledContent("状态") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusText)
                }
            }
            if let env = boxModel.boxData.syscfgs?.env, !env.isEmpty {
                LabeledContent("代理工具", value: [env, boxModel.boxData.syscfgs?.version ?? ""].joined(separator: " "))
            }
        }
    }

    private func saveURL() {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        DataSource.useAddress(trimmed)
        toastManager.showToast(message: "地址已保存")
    }

    private var statusColor: Color {
        guard apiManager.isApiUrlSet() else { return .orange }
        return boxModel.isDataLoaded ? .green : .secondary
    }

    private var statusText: String {
        guard apiManager.isApiUrlSet() else { return "未配置" }
        return boxModel.isDataLoaded ? "已连接" : "未连接"
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

// MARK: - 本机模式

/// Local mode's status: the bundled BoxJS, and how much data this Mac keeps.
private struct LocalModeRows: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @State private var summary: (keys: Int, bytes: Int)?

    var body: some View {
        LabeledContent("状态") {
            HStack(spacing: 6) {
                Circle()
                    .fill(boxModel.isDataLoaded ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(boxModel.isDataLoaded ? "BoxJS \(LocalMode.bundledVersion) 在本机运行" : "正在载入")
            }
        }
        LabeledContent("数据") {
            HStack(spacing: 10) {
                Text(summaryText)
                    .monospacedDigit()
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([LocalMode.shared.directory])
                }
                .controlSize(.small)
            }
        }
        .task(id: boxModel.isDataLoaded) {
            summary = await Task.detached { LocalMode.shared.store?.summary() }.value
        }
    }

    private var summaryText: String {
        guard let summary else { return "—" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(summary.bytes), countStyle: .file)
        return "\(summary.keys) 项 · \(size)"
    }
}

/// Copies a proxy tool's BoxJS data here (see `LocalImport`).
private struct LocalImportSection: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @State private var address = DataSource.previousAddress ?? ""
    @State private var importing = false
    @State private var outcome: String?
    @State private var failed = false

    var body: some View {
        Section {
            TextField("BoxJS 地址", text: $address, prompt: Text(verbatim: "http://192.168.1.5:9999"))
                .focusEffectDisabled()
                .font(.body.monospaced())
                .onSubmit(start)
            if let outcome {
                Text(outcome)
                    .font(.callout)
                    .foregroundStyle(failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        } header: {
            Text("从代理工具的 BoxJS 导入")
        } footer: {
            HStack(alignment: .top) {
                Text("只读取那边的数据，不会改动。导入的内容存成一个备份并马上恢复；本机原来有订阅或会话时，会先另存一个备份。")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: start) {
                    if importing { ProgressView().controlSize(.small) } else { Text("导入") }
                }
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || importing)
            }
        }
    }

    private func start() {
        let target = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !importing else { return }
        guard case .success(let box) = LocalMode.shared.box else {
            failed = true
            outcome = "本机数据打不开，详见日志"
            return
        }
        importing = true
        outcome = nil
        Task {
            do {
                let summary = try await LocalImport.run(from: target, into: box, transport: URLSessionScriptTransport.shared)
                failed = false
                var parts = ["\(summary.subscriptions) 个订阅", "\(summary.apps) 个应用的 \(summary.keys) 项数据", "\(summary.sessions) 个会话"]
                if summary.backups > 0 { parts.append("\(summary.backups) 个备份") }
                outcome = "已导入 " + parts.joined(separator: "、") + "。"
                appLog(.info, category: .app, "[本机] 从 BoxJS 导入：\(parts.joined(separator: "、"))")
                boxModel.fetchData()
            } catch {
                failed = true
                outcome = "导入失败：\(error)"
            }
            importing = false
        }
    }
}

// MARK: - 外观

private struct AppearanceSettingsPane: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @AppStorage(MacIconAppearance.userDefaultsKey) private var iconAppearance = MacIconAppearance.auto.rawValue
    @AppStorage(ThemePreference.storageKey) private var theme = ThemePreference.auto.rawValue

    private static let presets = ["#002FA7", "#007AFF", "#F7BB0E", "#7C3AED", "#0F7B5F", "#E5484D", "#8E8E93"]

    var body: some View {
        Form {
            Section {
                Picker("外观", selection: $theme) {
                    ForEach(ThemePreference.allCases, id: \.rawValue) { Text($0.displayName).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .tint(nil)  // neutral selection; the theme tint is for switches and primary buttons
                Picker("应用图标", selection: $iconAppearance) {
                    ForEach(MacIconAppearance.allCases, id: \.rawValue) { Text($0.displayName).tag($0.rawValue) }
                }
            }

            Section {
                accentRow(title: "浅色模式主题色", key: "color_light_primary", dark: false)
                accentRow(title: "深色模式主题色", key: "color_dark_primary", dark: true)
            } header: {
                Text("主题色")
            } footer: {
                Text("与 BoxJS 网页端共用同一个设置。按钮、选中行、开关和链接都从这个颜色推算：在 OKLCH 里保持色相，调整明度直到文字对比度达到 4.5:1，深色模式下自动提亮。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func accentRow(title: String, key: String, dark: Bool) -> some View {
        let hex = boxModel.boxData.usercfgs?.resolvedPrimaryHex(isDark: dark)
            ?? (dark ? UserConfig.defaultDarkPrimary : UserConfig.defaultLightPrimary)
        let palette = AccentPalette(hex: hex, dark: dark) ?? (dark ? .fallbackDark : .fallbackLight)
        return LabeledContent(title) {
            HStack(spacing: 6) {
                ForEach(Self.presets, id: \.self) { preset in
                    Button {
                        write(preset, key: key)
                    } label: {
                        Circle()
                            .fill(Color(hexString: preset))
                            .frame(width: 18, height: 18)
                            .overlay {
                                if preset.caseInsensitiveCompare(hex) == .orderedSame {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(preset)
                }
                ColorPicker("", selection: Binding(
                    get: { Color(hexString: hex) },
                    set: { color in
                        if let c = NSColor(color).usingColorSpace(.sRGB) {
                            write(OKLCH.hex((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))), key: key)
                        }
                    }
                ), supportsOpacity: false)
                .labelsHidden()
                Text(palette.fillHex)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
                    .help("实际使用的填充色")
            }
        }
    }

    private func write(_ hex: String, key: String) {
        boxModel.updateData(path: "usercfgs.\(key)", data: hex)
        Task { await boxModel.flushPendingDataUpdates() }
    }
}

// MARK: - BoxJS

private struct BoxJSSettingsPane: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @State private var httpapiDraft = ""

    var body: some View {
        Form {
            Section {
                toggle("勿扰模式", "静默所有弹窗确认", \.isMute, "isMute")
                toggle("勿扰查询警告", "跳过查询时的确认提示", \.isMuteQueryAlert, "isMuteQueryAlert")
                toggle("隐藏帮助", "在 BoxJS 网页端隐藏帮助", \.isHideHelp, "isHideHelp")
                toggle("隐藏 Box 图标", "隐藏顶栏 Box 图标", \.isHideBoxIcon, "isHideBoxIcon")
                toggle("隐藏我的标题", "隐藏「我的」标题栏", \.isHideMyTitle, "isHideMyTitle")
                toggle("隐藏编码", "在 BoxJS 中隐藏编码入口", \.isHideCoding, "isHideCoding")
                toggle("隐藏刷新", "隐藏刷新按钮", \.isHideRefresh, "isHideRefresh")
                toggle("网页调试", "开启网页调试模式", \.isDebugWeb, "isDebugWeb")
            } header: {
                Text("BoxJS 偏好")
            } footer: {
                Text("这些设置保存在 BoxJS 里，网页端和 iPhone 上的 Relay 共用。")
                    .foregroundStyle(.secondary)
            }

            if boxModel.boxData.syscfgs?.env == "Surge" {
                Section("Surge") {
                    if httpapis.isEmpty {
                        TextField("HTTP-API", text: $httpapiDraft, prompt: Text("examplekey@127.0.0.1:6166"))
                            .focusEffectDisabled()
                            .font(.body.monospaced())
                            .onSubmit(commitHttpapi)
                            .onAppear { httpapiDraft = boxModel.boxData.usercfgs?.httpapi ?? "" }
                    } else {
                        Picker("HTTP-API", selection: Binding(
                            get: { boxModel.boxData.usercfgs?.httpapi ?? "" },
                            set: { value in
                                boxModel.updateData(path: "usercfgs.httpapi", data: value)
                                Task { await boxModel.flushPendingDataUpdates() }
                            }
                        )) {
                            Text("未设置").tag("")
                            ForEach(httpapis, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(!boxModel.isDataLoaded)
        .onDisappear(perform: commitHttpapi)
    }

    private var httpapis: [String] {
        (boxModel.boxData.usercfgs?.httpapis ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func toggle(_ title: String, _ detail: String, _ keyPath: KeyPath<UserConfig, Bool?>, _ key: String) -> some View {
        Toggle(isOn: Binding(
            get: { boxModel.boxData.usercfgs?[keyPath: keyPath] ?? false },
            set: { value in
                boxModel.updateData(path: "usercfgs.\(key)", data: value)
                Task { await boxModel.flushPendingDataUpdates() }
            }
        )) {
            Text(title)
            Text(detail)
        }
    }

    private func commitHttpapi() {
        guard httpapis.isEmpty, httpapiDraft != (boxModel.boxData.usercfgs?.httpapi ?? "") else { return }
        boxModel.updateData(path: "usercfgs.httpapi", data: httpapiDraft)
        Task { await boxModel.flushPendingDataUpdates() }
    }
}

// MARK: - Shared

enum ThemePreference: String, CaseIterable, Hashable {
    case auto, light, dark

    static let storageKey = "appThemePreference"

    var displayName: String {
        switch self {
        case .auto: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Every shortcut, menu by menu as the menu bar lists them, for Help › 键盘快捷键.
enum ShortcutCatalog {
    struct Item {
        let title: String
        let keys: String
    }

    struct Group {
        let title: String
        let items: [Item]
    }

    static let sections: [Group] = [
        Group(title: "文件", items: [
            Item(title: "添加订阅…", keys: "⌘N"),
            Item(title: "导入 JSON…", keys: "⌘O"),
            Item(title: "添加文件（AI 助手）…", keys: "⇧⌘A"),
            Item(title: "新建备份", keys: "⇧⌘B"),
            Item(title: "导出数据…", keys: "⇧⌘E"),
            Item(title: "关闭窗口", keys: "⌘W")
        ]),
        Group(title: "编辑", items: [
            Item(title: "撤销 / 重做", keys: "⌘Z / ⇧⌘Z"),
            Item(title: "拷贝应用 ID", keys: "⇧⌘C"),
            Item(title: "查找", keys: "⌘F"),
            Item(title: "查找下一个 / 上一个", keys: "⌘G / ⇧⌘G")
        ]),
        Group(title: "显示", items: [
            Item(title: "隐藏边栏", keys: "⌃⌘S"),
            Item(title: "显示检查器", keys: "⌥⌘I"),
            Item(title: "AI 助手", keys: "⌘J"),
            Item(title: "重新载入", keys: "⌘R"),
            Item(title: "进入全屏幕", keys: "⌃⌘F")
        ]),
        Group(title: "前往", items: [
            Item(title: "收藏 / 全部应用 / 运行记录 / AI 助手", keys: "⌘1 – ⌘4"),
            Item(title: "后退 / 前进", keys: "⌘[ / ⌘]"),
            Item(title: "快速打开…", keys: "⌘K"),
            Item(title: "下一个错误", keys: "⌘'")
        ]),
        Group(title: "应用", items: [
            Item(title: "打开", keys: "↩ 或双击"),
            Item(title: "快速查看", keys: "空格 或 ⌘Y"),
            Item(title: "运行签到", keys: "⌘↩"),
            Item(title: "运行全部签到", keys: "⇧⌘↩"),
            Item(title: "收藏 / 取消收藏", keys: "⌘D"),
            Item(title: "切换会话", keys: "⌃1 – ⌃9"),
            Item(title: "下一个 / 上一个标签页", keys: "⌃⇥ / ⌃⇧⇥"),
            Item(title: "保存改动", keys: "⌘S"),
            Item(title: "在网页端打开", keys: "⌥⌘O"),
            Item(title: "清除应用数据…", keys: "⌘⌫")
        ]),
        Group(title: "列表里的单键（可在设置 › 键盘里关掉）", items: [
            Item(title: "上下移动", keys: "↑ ↓ 或 J K"),
            Item(title: "快速查看", keys: "空格")
        ]),
        Group(title: "快速面板", items: [
            Item(title: "上下移动", keys: "↑ ↓ 或 ⌃N ⌃P"),
            Item(title: "打开", keys: "↩"),
            Item(title: "运行", keys: "⌘↩"),
            Item(title: "直接运行第 1–9 个", keys: "⌘1 – ⌘9"),
            Item(title: "问 AI", keys: "⇥"),
            Item(title: "关闭", keys: "esc")
        ]),
        Group(title: "AI 助手", items: [
            Item(title: "发送", keys: "↩"),
            Item(title: "换行", keys: "⇧↩"),
            Item(title: "允许一次 / 总是允许 / 拒绝", keys: "↩ / ⌥↩ / esc")
        ]),
        Group(title: "帮助", items: [
            Item(title: "键盘快捷键", keys: "⌘/")
        ])
    ]
}

/// Help › 键盘快捷键 (also Settings › 键盘 › 查看菜单): the menu bar's shortcuts,
/// then the global ones as currently set.
struct KeyboardShortcutsView: View {
    @ObservedObject private var hotkeys = HotKeyCenter.shared

    var body: some View {
        Form {
            Section("全局") {
                ForEach(HotKeyCenter.Action.allCases) { action in
                    row(action.title, hotkeys.combos[action]?.display ?? "未设置")
                }
                ForEach(hotkeys.scripts) { script in
                    let target = HotKeyTarget.script(appID: script.appID)
                    row(hotkeys.title(for: target), script.combo?.display ?? "未设置")
                }
            }
            ForEach(ShortcutCatalog.sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items, id: \.title) { item in
                        row(item.title, item.keys)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 600)
    }

    private func row(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) {
            Text(keys)
                .monospaced()
                .foregroundStyle(.secondary)
        }
    }
}

extension Color {
    /// Lenient hex for swatches; invalid input shows gray.
    init(hexString: String) {
        if let rgb = OKLCH.parse(hexString) {
            self.init(.sRGB, red: rgb.0, green: rgb.1, blue: rgb.2)
        } else {
            self = .gray
        }
    }
}
