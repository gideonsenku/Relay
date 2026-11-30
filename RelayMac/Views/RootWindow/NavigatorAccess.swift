//
//  NavigatorAccess.swift
//  RelayMac
//
//  Pages call the navigator (open, go) far more than they read it. A view
//  that observes `MacNavigator` re-renders on every push and pop, so a list
//  under a pushed page would rebuild its rows and toolbar for nothing. Pages
//  reach it through `AppServices` instead, and the one thing they read — "am I
//  the top of the detail column" — is observed by a small modifier.
//

import SwiftUI

extension View {
    /// `focusedSceneValue` while the detail column shows its root page (nothing
    /// pushed), so the menu bar acts on the page the user sees.
    func rootFocusedSceneValue<Value>(_ keyPath: WritableKeyPath<FocusedValues, Value?>, _ value: Value) -> some View {
        modifier(RootFocusedSceneValue(keyPath: keyPath, value: value))
    }
}

private struct RootFocusedSceneValue<Value>: ViewModifier {
    @EnvironmentObject private var nav: MacNavigator
    let keyPath: WritableKeyPath<FocusedValues, Value?>
    let value: Value

    func body(content: Content) -> some View {
        content.focusedSceneValue(keyPath, nav.path.isEmpty ? value : nil)
    }
}
