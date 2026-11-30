//
//  AppQuickLookView.swift
//  RelayMac
//
//  Space on a row: a popover with the app at a glance without leaving the
//  list — what it does, its last run, sessions and scripts. Space or Esc
//  closes it, ↩ opens the app, ⌘↩ runs it.
//

import SwiftUI

struct AppQuickLookView: View {
    let app: AppModel
    let groupName: String
    let sessionCount: Int
    let open: () -> Void

    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accentPalette) private var palette
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AppIconView(app: app, size: 64, isDark: IconDarkness.isDark(colorScheme: colorScheme))
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 0) {
                        if !groupName.isEmpty { Text("\(groupName) · ") }
                        Text(app.id).monospaced()
                            .textSelection(.enabled)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Text(summary)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            VStack(spacing: 0) {
                Divider()
                HStack(alignment: .top, spacing: 8) {
                    stat("上次运行", lastRunText, tint: lastRun?.failed == true ? AppListTone.failText : nil)
                    stat("会话", sessionCount > 0 ? "\(sessionCount) 个" : "没有")
                    stat("脚本", "\(scriptCount) 个")
                }
                .padding(.vertical, 10)
                Divider()
            }

            HStack(spacing: 8) {
                Spacer()
                Button(action: open) {
                    HStack(spacing: 6) {
                        Text("打开")
                        Text("↩").foregroundStyle(.secondary)
                    }
                }
                .help("打开应用 (↩)")
                let running = runs.isBusy(appId: app.id)
                Button {
                    guard !running else { return }
                    AppServices.shared.run([app])
                } label: {
                    if running {
                        RunButtonLabel(title: "运行", isRunning: true, onAccentFill: true)
                            .labelStyle(.titleAndIcon)
                    } else {
                        HStack(spacing: 6) {
                            Text("运行")
                            Text("⌘↩").foregroundStyle(palette.onFillSecondary)
                        }
                    }
                }
                .prominentAccentButton()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(RunHistory.primaryScript(of: app) == nil)
                .help(running ? "正在运行…" : "运行脚本 (⌘↩)")
            }
        }
        .padding(16)
        .frame(width: 340)
        // Focusable so space and ↩ reach it, like Quick Look in Finder.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.space) {
            dismiss()
            return .handled
        }
        .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            open()
            return .handled
        }
    }

    private func stat(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .foregroundStyle(tint ?? .primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        AppsListView.summary(of: app).nilIfEmpty ?? "这个应用没有说明。作者：\(app.author.asHandle)"
    }

    private var lastRun: RunRecord? { runs.last(appId: app.id) }

    private var lastRunText: String {
        guard let record = lastRun else {
            return RunHistory.primaryScript(of: app) == nil ? "无脚本" : "还没运行过"
        }
        if record.isRunning { return "运行中…" }
        return "\(record.failed ? "失败" : "成功") · \(record.shortTime)"
    }

    private var scriptCount: Int {
        let own = (app.script ?? "").isEmpty ? 0 : 1
        return own + (app.scripts?.count ?? 0)
    }
}

// MARK: - Add subscription

struct AddSubscriptionSheet: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(\.dismiss) private var dismiss

    @State private var url = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加订阅")
                .font(.title3.weight(.semibold))
            Text("输入 BoxJS 订阅链接。订阅里的应用会出现在全部应用和边栏里。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("订阅链接", text: $url, prompt: Text("https://example.com/boxjs.json"))
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .onSubmit(add)
            HStack {
                Button("从剪贴板粘贴") {
                    if let text = NSPasteboard.general.string(forType: .string) {
                        url = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var trimmed: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        guard !trimmed.isEmpty, !working else { return }
        working = true
        let target = trimmed
        Task { @MainActor in
            let before = boxModel.boxData.appsubs.count
            await boxModel.addAppSub(url: target)
            working = false
            if boxModel.boxData.appsubs.count > before {
                toastManager.showToast(message: "订阅已添加")
                AppServices.shared.nav.go(.subscription(target))
            }
            dismiss()
        }
    }
}
