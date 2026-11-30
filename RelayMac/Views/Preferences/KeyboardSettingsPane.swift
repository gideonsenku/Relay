//
//  KeyboardSettingsPane.swift
//  RelayMac
//
//  Settings › 键盘 (design board "设置 · 键盘"): global shortcuts, one-key
//  shortcuts per app script, and the in-app keyboard switches. Click a field,
//  press the combination; ⎋ cancels, ⌫ clears. Conflicts with macOS, other
//  apps or Relay's own shortcuts show under the field and the old one stays.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Keyboard preferences other pages read.
enum KeyboardPreferences {
    /// 单键快捷键: J/K, F and space in lists. Lists check `singleKeyShortcutsEnabled`
    /// before handling a key press without modifiers.
    static let singleKeyShortcutsKey = "keyboard.singleKeyShortcuts"

    static var singleKeyShortcutsEnabled: Bool {
        UserDefaults.standard.object(forKey: singleKeyShortcutsKey) as? Bool ?? true
    }
}

struct KeyboardSettingsPane: View {
    @ObservedObject private var hotkeys = HotKeyCenter.shared
    @ObservedObject private var catalog = AppServices.shared.catalog
    @StateObject private var recording = HotKeyRecording()
    @AppStorage(KeyboardPreferences.singleKeyShortcutsKey) private var singleKeys = true
    @AppStorage(MenuBarItem.enabledKey) private var showInMenuBar = true
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Form {
            Section {
                ForEach(HotKeyCenter.Action.allCases) { action in
                    LabeledContent {
                        HotKeyField(target: .action(action), recording: recording)
                    } label: {
                        Text(action.title)
                        Text(action.detail)
                    }
                }
            } header: {
                Text("全局快捷键")
            } footer: {
                Text("在任何应用里都能用，Relay 需要在后台运行。和系统或其他应用冲突时会直接提示，不会悄悄失效。")
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(hotkeys.scripts) { script in
                    scriptRow(script)
                }
                addScriptMenu
            } header: {
                Text("脚本快捷键")
            } footer: {
                Text("按下就在后台运行，不打开窗口，结果用系统通知告诉你。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle(isOn: $singleKeys) {
                    Text("单键快捷键")
                    Text("列表里用 J/K 移动、F 收藏、空格快速查看。输入中文时容易误触可以关掉，带 ⌘ 的快捷键不受影响。")
                }
                .toggleStyle(.switch)
                Toggle(isOn: $showInMenuBar) {
                    Text("在菜单栏显示 Relay")
                    Text("全局快捷键需要 Relay 在后台运行；关掉窗口后它会留在菜单栏。")
                }
                .toggleStyle(.switch)
                LabeledContent {
                    Button("查看菜单") { openWindow(id: "shortcuts") }
                } label: {
                    Text("所有快捷键")
                    Text("菜单栏的每个菜单都列出了对应快捷键，也能用“帮助 › 搜索”查找")
                }
            } header: {
                Text("应用内")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text(recording.status)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.updatesFrequently)
                    Spacer()
                    Button("恢复默认") { recording.resetDefaults() }
                        .help("全局快捷键恢复为 ⌥Space 和 ⌃⌥R；脚本快捷键保持不变")
                }
                .padding(.top, 14)
            }
        }
        .formStyle(.grouped)
        .onDisappear { recording.cancel(status: nil) }
    }

    // MARK: Scripts

    private func scriptRow(_ script: ScriptHotKey) -> some View {
        let app = catalog.appsByID[script.appID]
        return LabeledContent {
            HotKeyField(target: .script(appID: script.appID), recording: recording)
        } label: {
            HStack(spacing: 10) {
                if let app {
                    AppIconView(app: app, size: 28, isDark: IconDarkness.isDark(colorScheme: colorScheme))
                } else {
                    AppIconView(iconURL: nil, title: script.appID, seed: script.appID, size: 28)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(app?.name ?? script.appID)
                    Text(app.map(Self.scriptDescription) ?? "没有在订阅里找到这个应用")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contextMenu {
            Button("移除") { recording.clear(.script(appID: script.appID)) }
        }
    }

    /// "jd.js · 签到": the script file, then its name when it isn't just the app's.
    static func scriptDescription(_ app: AppModel) -> String {
        guard let script = RunHistory.primaryScript(of: app) else { return "没有可运行的脚本" }
        let file = URL(string: script.script)?.lastPathComponent ?? script.script
        return script.name == app.name || script.name.isEmpty ? file : "\(file) · \(script.name)"
    }

    /// Runnable apps not bound yet: favorites first, then one submenu per subscription.
    private var addScriptMenu: some View {
        let bound = Set(hotkeys.scripts.map(\.appID))
        let favoriteIDs = AppServices.shared.boxModel.boxData.usercfgs?.favapps ?? []
        let favorites = favoriteIDs.compactMap { catalog.appsByID[$0] }.filter { isAvailable($0, bound) }
        return HStack {
            Menu {
                if !favorites.isEmpty {
                    Section("收藏") {
                        ForEach(favorites, id: \.id) { app in
                            Button(app.name) { recording.addScript(appID: app.id) }
                        }
                    }
                }
                ForEach(catalog.groups) { group in
                    let apps = group.apps.filter { isAvailable($0, bound) }
                    if !apps.isEmpty {
                        Menu(group.name) {
                            ForEach(apps, id: \.id) { app in
                                Button(app.name) { recording.addScript(appID: app.id) }
                            }
                        }
                    }
                }
            } label: {
                Label("添加脚本…", systemImage: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(catalog.appsByID.isEmpty)
            .help(catalog.appsByID.isEmpty ? "连上 BoxJS 后才能选择脚本" : "选择一个脚本，然后录制它的快捷键")
            Spacer()
        }
    }

    private func isAvailable(_ app: AppModel, _ bound: Set<String>) -> Bool {
        !bound.contains(app.id) && RunHistory.primaryScript(of: app) != nil
    }
}

// MARK: - Recording

/// Records one global shortcut at a time. While recording, key presses in the
/// Settings window go through a local monitor, so ⌘W or ⌘Q are captured (and
/// refused) instead of acting.
@MainActor
final class HotKeyRecording: ObservableObject {
    @Published private(set) var target: HotKeyTarget?
    /// Modifiers held so far, e.g. "⌃⌥".
    @Published private(set) var pending = ""
    /// The last refused combination per field.
    @Published private(set) var errors: [HotKeyTarget: String] = [:]
    @Published private(set) var status = HotKeyRecording.idleStatus

    static let idleStatus = "点按右侧的框，再按下新的组合键"

    #if DEBUG
    /// The pane on screen, for the snapshot driver.
    static weak var current: HotKeyRecording?

    init() {
        Self.current = self
    }

    /// The board's state: one field recording with ⌃⌥ held, another showing a refusal.
    /// Display only: no monitor, nothing saved.
    func debugShowBoardState() {
        target = .action(.runFavorites)
        pending = "⌃⌥"
        errors[.action(.quickPanel)] = "⌃Space 已被系统用于「选择上一个输入法」，换一个吧"
        status = "按下新的组合键；esc 取消，⌫ 清除"
    }

    func debugReset() {
        target = nil
        pending = ""
        errors = [:]
        status = Self.idleStatus
    }
    #endif

    private let center = HotKeyCenter.shared
    private var monitor: Any?
    private weak var window: NSWindow?

    func toggle(_ target: HotKeyTarget) {
        if self.target == target {
            cancel()
        } else {
            start(target)
        }
    }

    func start(_ target: HotKeyTarget) {
        if let current = self.target, current != target {
            dropIfEmpty(current)
        }
        removeMonitor()
        self.target = target
        pending = ""
        window = NSApp.keyWindow
        status = "按下新的组合键；esc 取消，⌫ 清除"
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.consumes(event) ?? false }
            return consumed ? nil : event
        }
    }

    /// Stops recording; a script row that never got a shortcut goes away again.
    func cancel(status text: String? = "已取消录制") {
        guard let target else { return }
        stop()
        dropIfEmpty(target)
        if let text { status = text }
    }

    func clear(_ target: HotKeyTarget) {
        let name = center.title(for: target)
        if self.target == target { stop() }
        errors[target] = nil
        switch target {
        case .action:
            center.set(nil, for: target)
            status = "已清除「\(name)」的快捷键"
        case .script(let appID):
            center.removeScript(appID: appID)
            status = "已移除「\(name)」的快捷键"
        }
    }

    func resetDefaults() {
        if let target { dropIfEmpty(target) }
        stop()
        errors = [:]
        center.resetActionsToDefaults()
        status = "已恢复默认快捷键"
    }

    func addScript(appID: String) {
        center.addScript(appID: appID)
        start(.script(appID: appID))
    }

    /// Whether the recorder takes the event (it then never reaches the window).
    private func consumes(_ event: NSEvent) -> Bool {
        guard let target else { return false }
        guard event.window === window else {
            // Typing in another window ends recording there.
            if event.type == .keyDown { cancel(status: nil) }
            return false
        }
        let mods = HotKeyCombo.carbonModifiers(event.modifierFlags)
        if event.type == .flagsChanged {
            pending = HotKeyCombo.symbols(mods)
            return false
        }
        switch Int(event.keyCode) {
        case kVK_Tab where mods == 0 || mods == UInt32(shiftKey):
            cancel(status: nil)
            return false // focus moves on
        case kVK_Escape where mods == 0:
            cancel()
            return true
        case kVK_Delete where mods == 0, kVK_ForwardDelete where mods == 0:
            clear(target)
            return true
        default:
            break
        }
        guard let combo = HotKeyCombo(event: event) else {
            errors[target] = "全局快捷键至少要包含 ⌘、⌃ 或 ⌥ 中的一个"
            pending = ""
            return true
        }
        if let problem = center.set(combo, for: target) {
            errors[target] = problem
            pending = ""
            return true
        }
        errors[target] = nil
        stop()
        status = "「\(center.title(for: target))」改为 \(combo.display)"
        return true
    }

    private func stop() {
        removeMonitor()
        target = nil
        pending = ""
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func dropIfEmpty(_ target: HotKeyTarget) {
        if case .script(let appID) = target, center.combo(for: target) == nil {
            center.removeScript(appID: appID)
            errors[target] = nil
        }
    }
}

// MARK: - Field

/// The recorder: a field showing the shortcut (or 点按以录制), a clear button
/// when one is set, and the reason under it when the last try was refused.
struct HotKeyField: View {
    let target: HotKeyTarget
    @ObservedObject var recording: HotKeyRecording
    @ObservedObject private var center = HotKeyCenter.shared
    @Environment(\.accentPalette) private var palette

    var body: some View {
        let isRecording = recording.target == target
        let combo = center.combo(for: target)
        let error = recording.errors[target] ?? center.issues[target]
        let name = center.title(for: target)
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    recording.toggle(target)
                } label: {
                    Text(label(isRecording: isRecording, combo: combo))
                        .foregroundStyle(isRecording ? AnyShapeStyle(palette.text)
                                         : combo == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                }
                .buttonStyle(HotKeyFieldStyle(isRecording: isRecording, hasError: error != nil, palette: palette))
                .accessibilityLabel("\(name)的快捷键")
                .accessibilityValue(isRecording ? "正在录制" : (combo?.display ?? "未设置"))
                .accessibilityHint("点按后按下新的组合键")

                Button {
                    recording.clear(target)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("清除")
                .accessibilityLabel("清除\(name)的快捷键")
                .opacity(combo != nil && !isRecording ? 1 : 0)
                .disabled(combo == nil || isRecording)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 320, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    private func label(isRecording: Bool, combo: HotKeyCombo?) -> String {
        if isRecording {
            return recording.pending.isEmpty ? "按下快捷键…" : recording.pending + "…"
        }
        return combo?.display ?? "点按以录制"
    }
}

/// A text-field-like well: system text background and separator, the theme's
/// focus ring while recording, red edge after a refused combination.
private struct HotKeyFieldStyle: ButtonStyle {
    let isRecording: Bool
    let hasError: Bool
    let palette: AccentPalette

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.body)
            .tracking(1)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minWidth: 156, minHeight: 24)
            .background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(edge, lineWidth: isRecording || hasError ? 1 : 0.5)
            }
            .overlay {
                if isRecording {
                    shape.inset(by: -2.5).stroke(palette.focusRing, lineWidth: 3)
                }
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }

    private var edge: Color {
        if isRecording { return palette.fill }
        if hasError { return .red }
        return Color(nsColor: .separatorColor)
    }
}
