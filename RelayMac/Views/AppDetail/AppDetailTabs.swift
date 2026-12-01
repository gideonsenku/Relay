//
//  AppDetailTabs.swift
//  RelayMac
//
//  The tabs of the app detail panel (方向 D): settings as label-left /
//  control-right rows divided by hairlines, sessions as cards, scripts with a
//  run button each, the stored keys in a bordered list, and Relay's runs.
//

import SwiftUI

// MARK: - Settings

struct AppSettingsTab: View {
    let app: AppModel
    @ObservedObject var drafts: SettingDrafts

    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if app.hasDescription {
                CollapsibleDescription(app: app)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
            }
            if let settings = app.settings, !settings.isEmpty {
                ForEach(settings) { setting in
                    SettingField(
                        setting: setting,
                        value: drafts.binding(for: setting, undoManager: undoManager),
                        changed: drafts.isChanged(setting)
                    )
                    .padding(.vertical, 13)
                    .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
                }
            } else {
                Text("这个应用没有可以修改的设置。")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
                    .padding(.top, 18)
            }
        }
    }
}

// MARK: - Sessions

struct AppSessionsTab: View {
    let app: AppModel
    let showImport: () -> Void

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    @State private var renameTarget: Session?
    @State private var deleteTarget: Session?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("会话是这个应用全部数据的一份快照。切换后写回 BoxJS，脚本下次运行就用这个账号。")
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
                .lineSpacing(2)
                .padding(.top, 14)
                .padding(.bottom, 4)
            ForEach(sessions) { session in
                card(session)
            }
            if sessions.isEmpty {
                Text("还没有保存过会话")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
            HStack(spacing: 6) {
                Button(action: saveCurrent) {
                    Label("把当前数据存为会话", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.rSecondary)
                Button("导入会话…", action: showImport)
                    .buttonStyle(.rGhost)
            }
            .padding(.top, 4)
        }
        .confirmationDialog(
            "删除会话「\(deleteTarget?.name ?? "")」？",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let session = deleteTarget {
                    boxModel.delAppSession(sessionId: session.id)
                    toastManager.showToast(message: "已删除会话")
                }
            }
        } message: {
            Text("只删除这份快照，应用当前的数据不受影响。")
        }
    }

    private var sessions: [Session] {
        boxModel.boxData.sessions.filter { $0.appId == app.id }
    }

    private var currentID: String? {
        boxModel.boxData.curSessions?[app.id]
    }

    private func card(_ session: Session) -> some View {
        let isCurrent = session.id == currentID
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 12) {
            Text(String(session.name.first ?? "?"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(RColor.text)
                .frame(width: 28, height: 28)
                .background(RColor.chip, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(session.name)
                    .font(RFont.bodyMedium)
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                Text("\(session.datas.count) 项数据 · \(AppDetailFormat.day(session.createTime))保存")
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
            }
            Spacer(minLength: 8)
            if isCurrent {
                Text("正在使用")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.text)
            } else {
                Button("切换") { use(session) }
                    .buttonStyle(.rSecondary)
                    .help("把这份快照写回应用数据")
            }
            Menu {
                Button("切换到这个会话") { use(session) }
                    .disabled(isCurrent)
                Button("克隆") {
                    boxModel.cloneAppSession(session)
                    toastManager.showToast(message: "已克隆")
                }
                Button("重命名…") { renameTarget = session }
                Button("拷贝 JSON") {
                    PlatformBridge.copyToPasteboard(session.jsonValue.prettyJSONText)
                    toastManager.showToast(message: "已拷贝会话")
                }
                Divider()
                Button("删除…", role: .destructive) { deleteTarget = session }
            } label: {
                Label("会话操作", systemImage: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.rIcon)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .background(isCurrent ? RSelectionTint.fill(palette, dark: colorScheme == .dark) : .clear, in: shape)
        .overlay(shape.strokeBorder(isCurrent ? palette.fill.opacity(0.35) : RColor.line, lineWidth: 1))
        .contentShape(shape)
        .onTapGesture(count: 2) { if !isCurrent { use(session) } }
        .popover(isPresented: Binding(
            get: { renameTarget?.id == session.id },
            set: { if !$0 { renameTarget = nil } }
        ), arrowEdge: .leading) {
            RenameSessionPopover(session: session)
                .environmentObject(boxModel)
                .environmentObject(toastManager)
        }
    }

    private func use(_ session: Session) {
        AppDetailActions.use(session, boxModel: boxModel, toast: toastManager)
    }

    private func saveCurrent() {
        // An app without `keys` gets an empty session: snapshotting every stored key
        // would make applying the session overwrite other apps' data.
        let datas = boxModel.boxData.loadAppDataInfo(for: app).datas
        boxModel.saveAppSession(app: app, datas: datas)
        toastManager.showToast(message: "已保存当前数据为新会话")
    }
}

// MARK: - Scripts

struct AppScriptsTab: View {
    let app: AppModel
    let scripts: [RunScript]

    @ObservedObject private var runs = RunHistory.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(scripts.enumerated()), id: \.offset) { _, script in
                row(script)
                    .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
            }
        }
        .padding(.top, 6)
    }

    private func row(_ script: RunScript) -> some View {
        let url = RunHistory.resolvedScriptURL(script.script)
        let last = runs.records.first { $0.scriptURL == url }
        let running = AppDetailActions.isRunning(script, app: app, runs: runs)
        return HStack(spacing: 12) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(RColor.text2)
                .frame(width: 30, height: 30)
                .background(RColor.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(AppDetailFormat.scriptFileName(url))
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle(script, last: last))
                    .font(RFont.caption)
                    .foregroundStyle(last?.failed == true ? RColor.err : RColor.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                guard !running else { return }
                AppDetailActions.run(script, app: app)
            } label: {
                RunButtonLabel(title: "运行", isRunning: running, showsIconWhenIdle: false, spinnerSize: .mini)
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.rSecondary)
            .frame(minWidth: 76)
            .help(running ? "正在运行…" : "运行 \(AppDetailFormat.scriptFileName(url))")
        }
        .padding(.vertical, 12)
        .help(url)
        .contextMenu {
            Button("拷贝脚本地址") { PlatformBridge.copyToPasteboard(url) }
            if let last {
                Button("查看上次运行") { AppServices.shared.nav.open(.run(id: last.id)) }
            }
        }
    }

    private func subtitle(_ script: RunScript, last: RunRecord?) -> String {
        guard let last, !last.isRunning else { return script.name }
        return "\(script.name) · 上次\(last.resultText) · \(AppDetailFormat.time(last.startedAt))"
    }
}

// MARK: - Data

struct AppDataTab: View {
    let app: AppModel
    let clear: () -> Void

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BoxJS 里属于这个应用的键")
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                Spacer()
                Button("拷贝全部 JSON", action: copyAll)
                    .buttonStyle(RButtonStyle(kind: .secondary, height: 26))
            }
            .padding(.top, 14)

            VStack(spacing: 0) {
                ForEach(Array(values.enumerated()), id: \.element.key) { index, item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.key)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(RColor.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(AppDetailFormat.valueSummary(item.val, previewLong: true))
                                .font(RFont.mono)
                                .foregroundStyle(RColor.text2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Button {
                            copy(item)
                        } label: {
                            Label("拷贝", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.rIcon(size: 26))
                        .disabled(item.val.isEmptyValue)
                        .help("拷贝 \(item.key) 的值")
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .padding(.vertical, 9)
                    .overlay(alignment: .bottom) {
                        if index < values.count - 1 { RColor.line2.frame(height: 1) }
                    }
                    .help(String(item.val.displayText.prefix(600)))
                    .contextMenu {
                        Button("拷贝值") { copy(item) }
                        Button("拷贝键名") { PlatformBridge.copyToPasteboard(item.key) }
                    }
                }
            }
            .rCard()

            Button("清除数据…", action: clear)
                .buttonStyle(.rDestructive)
                .padding(.top, 4)
        }
    }

    private var values: [SessionData] {
        boxModel.boxData.loadAppDataInfo(for: app).datas
    }

    private func copy(_ item: SessionData) {
        PlatformBridge.copyToPasteboard(item.val.displayText)
        toastManager.showToast(message: "已拷贝 \(item.key)")
    }

    private func copyAll() {
        var result: [String: JSONValue] = [:]
        for item in values { result[item.key] = boxModel.boxData.datas[item.key] ?? .null }
        PlatformBridge.copyToPasteboard(JSONValue.object(result).prettyJSONText)
        toastManager.showToast(message: "已拷贝数据")
    }
}

// MARK: - Runs

/// Relay's own record of this app's runs (BoxJS keeps none).
struct AppRunsTab: View {
    let app: AppModel

    @ObservedObject private var runs = RunHistory.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if records.isEmpty {
                Text("还没在 Relay 里运行过")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ForEach(records) { record in
                    AppRunRow(record: record, showScript: record.scriptName != app.name)
                        .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
                }
            }
            Text("只有在 Relay 里运行的脚本有记录；代理工具按计划运行的不在这里。")
                .font(RFont.caption)
                .foregroundStyle(RColor.text2)
                .padding(.top, 12)
        }
        .padding(.top, 6)
    }

    private var records: [RunRecord] {
        Array(runs.records(appId: app.id).prefix(50))
    }
}

private struct AppRunRow: View {
    let record: RunRecord
    let showScript: Bool

    @Environment(\.accentPalette) private var palette
    @State private var hovering = false

    var body: some View {
        Button {
            AppServices.shared.nav.open(.run(id: record.id))
        } label: {
            HStack(spacing: 12) {
                RunState(record: record).indicator(palette: palette)
                    .frame(width: 12)
                Text(title)
                    .font(RFont.small)
                    .foregroundStyle(record.failed ? RColor.err : RColor.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !record.isRunning {
                    Text(record.durationText)
                        .font(RFont.caption)
                        .foregroundStyle(RColor.text2)
                        .monospacedDigit()
                }
                Text(AppDetailFormat.time(record.startedAt))
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .monospacedDigit()
                    .frame(minWidth: 84, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(RColor.text2.opacity(hovering ? 1 : 0.5))
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(record.failureSummary ?? "查看这次运行")
    }

    private var title: String {
        let result: String
        switch record.succeeded {
        case nil: result = "运行中…"
        case true?: result = "成功"
        case false?: result = record.failureSummary ?? "失败"
        }
        return showScript ? "\(record.scriptName) · \(result)" : result
    }
}
