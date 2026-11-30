//
//  NavigationHistory.swift
//  RelayMac
//
//  前往 › 前进 (⌘]): pages popped off the detail column's path, whichever way
//  they were left (⌘[, the toolbar's back button, a swipe), so they can be
//  reopened in order. Opening anything else, or switching sidebar sections,
//  clears it — the same rules as a browser.
//

import Combine
import SwiftUI

@MainActor
final class NavigationHistory: ObservableObject {
    static let shared = NavigationHistory()

    /// Routes to reopen; the last one is next.
    @Published private(set) var forwardStack: [MacRoute] = []

    var canGoForward: Bool { !forwardStack.isEmpty }

    private var last: [MacRoute]
    private var lastSidebar: SidebarItem?
    private var cancellable: AnyCancellable?

    private init() {
        let nav = AppServices.shared.nav
        last = nav.path
        lastSidebar = nav.sidebar
        // `@Published` emits before the property changes, so read the sidebar
        // on the next turn, once a section switch has also emptied the path.
        cancellable = nav.$path
            .receive(on: RunLoop.main)
            .sink { [weak self] path in self?.pathChanged(path) }
    }

    func forward() {
        guard let route = forwardStack.last else { return }
        AppServices.shared.nav.open(route)
    }

    private func pathChanged(_ path: [MacRoute]) {
        let sidebar = AppServices.shared.nav.sidebar
        defer {
            last = path
            lastSidebar = sidebar
        }
        var stack = forwardStack
        if sidebar != lastSidebar {
            stack = []
        } else if path.count < last.count, Array(last.prefix(path.count)) == path {
            // Went back: the popped pages can be reopened, nearest first.
            stack.append(contentsOf: last[path.count...].reversed())
        } else if path.count > last.count, Array(path.prefix(last.count)) == last {
            for route in path[last.count...] {
                if stack.last == route {
                    stack.removeLast()
                } else {
                    stack = []
                }
            }
        } else if path != last {
            stack = []
        }
        // Publishing an unchanged stack would re-render the page and the menus
        // a second time right after every push.
        if stack != forwardStack { forwardStack = stack }
    }
}
