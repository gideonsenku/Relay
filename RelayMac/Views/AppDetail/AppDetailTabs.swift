//
//  AppDetailTabs.swift
//  RelayMac
//
//  The 会话 / 脚本 / 数据 / 运行记录 tabs of an app page: one grouped section
//  each, under the app header, two-line rows with one action on the right.
//  They are sections, not forms: every tab shares the page's one `Form`, so a
//  tab switch swaps rows instead of building a new scroll view.
//

import SwiftUI

// MARK: - Sessions

struct AppSessionsSection: View {
    let app: AppModel
    let showImport: () -> Void

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager

    @State private var renameTarget: Session?
    @State private var deleteTarget: Session?

    var body: some View {
        Section {
            if sessions.isEmpty {
                Text("还没有会话。会话是这个应用全部数据的一份快照，适合切换多个账号。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sessions) { session in
                    row(session)
                }
            }
        } header: {
            AppSectionHeader(app: app, title: "会话")
        } footer: {
            footer
        }
    }

    // Presentations hang off one view: on a section they would repeat per row.
    private var footer: some View {
        HStack {
            Button("将当前数据存为新会话", action: saveCurrent)
            Button("导入会话…", action: showImport)
            Spacer()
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

    private func row(_ session: Session) -> some View {
        let isCurrent = session.id == currentID
        return LabeledContent {
            HStack(spacing: 8) {
                if isCurrent {
                    AppDetailBadge(text: "当前", large: true)
                } else {
                    Button("切换") { use(session) }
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
                    Label("更多", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        } label: {
            Text(session.name)
            Text("\(session.datas.count) 项数据 · \(AppDetailFormat.day(session.createTime))保存")
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !isCurrent { use(session) } }
        .popover(isPresented: Binding(
            get: { renameTarget?.id == session.id },
            set: { if !$0 { renameTarget = nil } }
        ), arrowEdge: .trailing) {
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

struct AppScriptsSection: View {
    let app: AppModel
    let scripts: [RunScript]

    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @ObservedObject private var runs = RunHistory.shared

    var body: some View {
        Section {
            ForEach(Array(scripts.enumerated()), id: \.offset) { _, script in
                row(script)
            }
        } header: {
            AppSectionHeader(app: app, title: "脚本")
        }
    }

    private func row(_ script: RunScript) -> some View {
        let url = RunHistory.resolvedScriptURL(script.script)
        let last = runs.records.first { $0.scriptURL == url }
        let running = AppDetailActions.isRunning(script, app: app, runs: runs)
        return LabeledContent {
            Button {
                guard !running else { return }
                AppDetailActions.run(script, app: app)
            } label: {
                RunButtonLabel(title: "运行", isRunning: running, showsIconWhenIdle: false, spinnerSize: .mini)
                    .labelStyle(.titleAndIcon)
            }
            .help(running ? "正在运行…" : "运行 \(AppDetailFormat.scriptFileName(url))")
        } label: {
            Text(AppDetailFormat.scriptFileName(url))
                .monospaced()
                .lineLimit(1)
                .truncationMode(.middle)
            Text(subtitle(script, last: last))
                .lineLimit(1)
        }
        .help(url)
        .contextMenu {
            Button("拷贝脚本地址") { PlatformBridge.copyToPasteboard(url) }
            if let last {
                Button("查看上次运行") { nav.open(.run(id: last.id)) }
            }
        }
    }

    private func subtitle(_ script: RunScript, last: RunRecord?) -> String {
        guard let last, !last.isRunning else { return script.name }
        return "\(script.name) · 上次\(last.resultText) · \(AppDetailFormat.time(last.startedAt))"
    }
}

// MARK: - Data

struct AppDataSection: View {
    let app: AppModel
    let clear: () -> Void

    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager

    var body: some View {
        Section {
            ForEach(values, id: \.key) { item in
                LabeledContent {
                    Button("拷贝") { copy(item) }
                        .disabled(item.val.isEmptyValue)
                } label: {
                    Text(item.key)
                        .monospaced()
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(AppDetailFormat.valueSummary(item.val, previewLong: false))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .help(String(item.val.displayText.prefix(600)))
                .contextMenu {
                    Button("拷贝值") { copy(item) }
                    Button("拷贝键名") { PlatformBridge.copyToPasteboard(item.key) }
                }
            }
        } header: {
            AppSectionHeader(app: app, title: "数据键")
        } footer: {
            HStack {
                Button("拷贝全部 JSON", action: copyAll)
                Spacer()
                Button("清除数据…", role: .destructive, action: clear)
            }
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
struct AppRunsSection: View {
    let app: AppModel

    /// Not observed: see NavigatorAccess.swift.
    private var nav: MacNavigator { AppServices.shared.nav }
    @ObservedObject private var runs = RunHistory.shared

    var body: some View {
        Section {
            if records.isEmpty {
                Text("还没有在 Relay 里运行过。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(records) { record in
                    Button {
                        nav.open(.run(id: record.id))
                    } label: {
                        row(record)
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            AppSectionHeader(app: app, title: "运行记录")
        } footer: {
            Text("只有在 Relay 里运行的脚本有记录；代理工具按计划运行的不在这里。")
                .foregroundStyle(.secondary)
        }
    }

    private var records: [RunRecord] {
        Array(runs.records(appId: app.id).prefix(50))
    }

    private func row(_ record: RunRecord) -> some View {
        LabeledContent {
            Image(systemName: "chevron.forward")
                .foregroundStyle(.tertiary)
        } label: {
            HStack(spacing: 6) {
                AppRunStatusIcon(record: record)
                Text(title(record))
            }
            Text(subtitle(record))
        }
        .contentShape(Rectangle())
        .help(record.failureSummary ?? "查看这次运行")
    }

    private func title(_ record: RunRecord) -> String {
        switch record.succeeded {
        case nil: return "运行中…"
        case true?: return "运行成功"
        case false?: return "运行失败"
        }
    }

    private func subtitle(_ record: RunRecord) -> String {
        var parts = [AppDetailFormat.time(record.startedAt), record.trigger.label]
        if !record.isRunning { parts.append(record.durationText) }
        if record.scriptName != app.name { parts.insert(record.scriptName, at: 0) }
        return parts.joined(separator: " · ")
    }
}

/// Semantic status glyph: green check, red cross, or a spinner while running.
struct AppRunStatusIcon: View {
    let record: RunRecord

    var body: some View {
        if record.isRunning {
            ProgressView().controlSize(.mini)
        } else {
            Image(systemName: record.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(record.failed ? Color.red : Color.green)
                .accessibilityLabel(record.failed ? "失败" : "成功")
        }
    }
}
