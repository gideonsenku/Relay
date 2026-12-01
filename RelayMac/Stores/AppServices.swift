//
//  AppServices.swift
//  RelayMac
//
//  The objects the window, the menu bar commands and the quick panel share.
//  Relay for Mac has one main window, so one navigator is enough; the quick
//  panel (an AppKit panel outside the SwiftUI scene graph) reaches the same
//  state through here.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class AppServices {
    static let shared = AppServices()

    let boxModel = BoxJsViewModel()
    let toast = ToastManager()
    let catalog = AppCatalog()
    let nav = MacNavigator()
    /// The one assistant: the AI 助手 page, the run detail's ⌘J panel and the
    /// quick panel's "问 AI" all show and drive this conversation.
    let assistant: AssistantViewModel
    let assistantPage = AssistantPageState()

    /// Captured from the main window so AppKit code can reopen it after it was closed.
    var openMainWindowAction: (() -> Void)?

    private var cancellables = Set<AnyCancellable>()

    private init() {
        // Local mode: requests to `ApiManager.localURL` are answered by BoxJS inside the app.
        NetworkProvider.localBackend = LocalMode.shared
        assistant = Self.makeAssistant()
        boxModel.toastManager = toast
        assistant.boxModel = boxModel
        boxModel.$boxData
            .sink { [weak catalog] data in catalog?.rebuild(from: data) }
            .store(in: &cancellables)
        // A write waiting for approval while Relay is in the background bounces the Dock icon.
        assistant.$phase
            .removeDuplicates()
            .sink { phase in
                if phase == .awaitingApproval, !NSApp.isActive {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
            .store(in: &cancellables)
    }

    /// DEBUG `-RelayAssistantDir <folder>` keeps conversations and their files
    /// there instead of Application Support (end-to-end runs and snapshots).
    private static func makeAssistant() -> AssistantViewModel {
        #if DEBUG
        if let dir = UserDefaults.standard.string(forKey: "RelayAssistantDir") {
            let root = URL(fileURLWithPath: dir, isDirectory: true)
            return AssistantViewModel(store: AssistantConversationStore(directory: root.appendingPathComponent("Conversations")),
                                      fileStore: AssistantFileStore(root: root.appendingPathComponent("Files")))
        }
        #endif
        return AssistantViewModel()
    }

    func showMainWindow() {
        // From the menu bar only (no Dock icon) back to a normal app.
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(Self.mainWindowID) == true }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
    }

    static let mainWindowID = "main"

    // MARK: Running

    /// Runs the apps one after another (BoxJS runs scripts in its own process,
    /// and parallel runs of check-in scripts trip rate limits) and reports once.
    func run(_ apps: [AppModel], trigger: RunRecord.Trigger = .manual) {
        let withScript = apps.filter { RunHistory.primaryScript(of: $0) != nil }
        guard !withScript.isEmpty else {
            toast.showToast(message: apps.count == 1 ? "「\(apps[0].name)」没有可运行的脚本" : "所选应用都没有可运行的脚本")
            return
        }
        // An app already running or waiting its turn isn't queued again.
        let history = RunHistory.shared
        let runnable = withScript.filter { !history.isBusy(appId: $0.id) }
        guard !runnable.isEmpty else {
            toast.showToast(message: withScript.count == 1 ? "「\(withScript[0].name)」正在运行" : "所选应用都在运行")
            return
        }
        // A batch already going takes these apps at the end of its queue on the
        // activity card; the apps themselves still run in this call's order.
        let activity = RunActivity.shared
        if let batch = activity.batch, !batch.finished {
            activity.append(names: runnable.map(\.name))
        } else {
            activity.start(names: runnable.map(\.name))
        }
        history.enqueue(runnable.map(\.id))
        Task { @MainActor in
            var failures: [RunRecord] = []
            for app in runnable {
                let record = await RunHistory.shared.run(app: app, trigger: trigger)
                if let record, record.failed { failures.append(record) }
                activity.advance(after: record)
            }
            // Scripts write their results into BoxJS data.
            boxModel.fetchData()
            // In the window the sidebar's activity card reports the result; a run
            // from the quick panel or a hotkey also gets a toast.
            guard trigger != .manual else { return }
            if runnable.count == 1 {
                let name = runnable[0].name
                toast.showToast(message: failures.isEmpty ? "\(name) 运行完成" : "\(name) 运行失败：\(failures[0].failureSummary ?? "")")
            } else {
                toast.showToast(message: failures.isEmpty
                                ? "\(runnable.count) 个脚本运行完成"
                                : "\(runnable.count) 个脚本运行完成，\(failures.count) 个失败")
            }
        }
    }

    func runFavorites(trigger: RunRecord.Trigger = .manual) {
        let favs = (boxModel.boxData.usercfgs?.favapps ?? []).compactMap { catalog.appsByID[$0] }
        guard !favs.isEmpty else {
            toast.showToast(message: "还没有收藏的应用")
            return
        }
        run(favs, trigger: trigger)
    }
}
