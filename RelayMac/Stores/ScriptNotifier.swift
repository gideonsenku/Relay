//
//  ScriptNotifier.swift
//  RelayMac
//
//  macOS notifications for local mode: what scripts post (`$notification.post`,
//  Env.js's `$.msg`), and scheduled runs that failed. In proxy-tool mode the
//  proxy tool on the phone shows scripts' notifications, so nothing comes here.
//
//  Permission is asked the first time there is something to show. Clicking a
//  notification opens its link (web links only; app links point at iPhone apps)
//  or, for a failed run, that run in 运行记录.
//

import AppKit
@preconcurrency import UserNotifications

@MainActor
final class ScriptNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ScriptNotifier()

    /// Settings › 通用 › 本机通知.
    static let scriptsKey = "notifications.scripts"
    static let failuresKey = "notifications.taskFailures"

    private static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }

    func start() {
        UNUserNotificationCenter.current().delegate = self
    }

    func post(_ note: ScriptNotification) {
        guard Self.isOn(Self.scriptsKey) else { return }
        var info: [String: String] = [:]
        if let link = note.openURL, let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) {
            info["url"] = link
        }
        deliver(title: note.title.isEmpty ? "Relay" : note.title, subtitle: note.subtitle, body: note.body, info: info)
    }

    func taskFailed(name: String, record: RunRecord) {
        guard Self.isOn(Self.failuresKey) else { return }
        deliver(title: "\(name) 定时运行失败", subtitle: "", body: record.failureSummary ?? "点开查看运行记录",
                info: ["run": record.id.uuidString])
    }

    private func deliver(title: String, subtitle: String, body: String, info: [String: String]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        content.userInfo = info
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { center.add(request) }
                }
            case .authorized, .provisional:
                center.add(request)
            default:
                break
            }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Shown even while Relay is in front: a scheduled run's result is worth seeing.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let link = info["url"] as? String
        let run = (info["run"] as? String).flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            if let link, let url = URL(string: link) {
                NSWorkspace.shared.open(url)
            } else {
                AppServices.shared.showMainWindow()
                if let run { AppServices.shared.nav.open(.run(id: run)) }
            }
        }
        completionHandler()
    }
}
