//
//  NavigatorAccess.swift
//  RelayMac
//
//  Pages call the navigator (open, go) far more than they read it, so they
//  reach it through `AppServices` instead of observing it. With no pushed
//  pages any more, a page's commands are simply the window's while it shows.
//

import SwiftUI

extension View {
    /// `focusedSceneValue` for the page on screen, so the menu bar acts on it.
    func rootFocusedSceneValue<Value>(_ keyPath: WritableKeyPath<FocusedValues, Value?>, _ value: Value) -> some View {
        focusedSceneValue(keyPath, value)
    }
}
