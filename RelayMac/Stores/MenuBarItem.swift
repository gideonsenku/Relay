//
//  MenuBarItem.swift
//  RelayMac
//
//  在菜单栏显示 Relay (Settings › 键盘 › 应用内): a status item showing that
//  Relay is running for its global shortcuts, with the few things worth doing
//  from there. Started with the hotkeys at launch; follows the setting live.
//

import AppKit

@MainActor
final class MenuBarItem: NSObject {
    static let shared = MenuBarItem()

    static let enabledKey = "menuBar.showStatusItem"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private var item: NSStatusItem?
    private var observer: NSObjectProtocol?

    func start() {
        update()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { MenuBarItem.shared.update() }
        }
    }

    private func update() {
        if Self.isEnabled {
            guard item == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Relay 正在后台运行")
            image?.isTemplate = true
            item.button?.image = image
            item.button?.toolTip = "Relay"
            item.menu = makeMenu()
            self.item = item
        } else if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        add("打开 Relay", #selector(showWindow))
        add("快速打开…", #selector(showQuickPanel))
        add("运行全部签到", #selector(runFavorites))
        menu.addItem(.separator())
        add("设置…", #selector(showSettings))
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Relay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return menu
    }

    @objc private func showWindow() {
        NSApp.unhide(nil)
        AppServices.shared.showMainWindow()
    }

    @objc private func showQuickPanel() {
        QuickPanelController.shared.show(mode: .global)
    }

    @objc private func runFavorites() {
        AppServices.shared.runFavorites(trigger: .manual)
    }

    /// The SwiftUI Settings scene opens from the app menu's 设置… item.
    @objc private func showSettings() {
        NSApp.activate()
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let index = appMenu.items.firstIndex(where: {
                  $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command
              }) else { return }
        appMenu.performActionForItem(at: index)
    }
}
