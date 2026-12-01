//
//  TasksSnapshot.swift
//  RelayMac
//
//  DEBUG only: the `newtask` step of `SnapshotDriver`. Shows 新建定时任务 in a
//  window of its own (a sheet can't be opened from outside its page) and writes
//  `newtask<suffix>.png`. Nothing is created: the sheet's 创建 isn't pressed.
//

#if DEBUG
import AppKit
import SwiftUI

extension SnapshotDriver {
    static func snapshotNewTask(into folder: URL, suffix: String) async {
        let services = AppServices.shared
        let sheet = NewTaskSheet { _ in }
            .themedAccent()
            .environmentObject(services.catalog)
            .environmentObject(services.boxModel)
            .environmentObject(ApiManager.shared)
        let window = NSWindow(contentViewController: NSHostingController(rootView: sheet))
        window.styleMask = [.titled]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = mainWindow?.effectiveAppearance
        window.center()
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(2))
        snapshot(window, to: folder.appendingPathComponent("newtask\(suffix).png"))
        window.orderOut(nil)
    }
}
#endif
