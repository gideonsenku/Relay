//
//  RunButtonLabel.swift
//  RelayMac
//
//  The loading state of every run button, as in the design: while the script
//  runs (or waits its turn in a batch) the label reads 运行中… with a spinner
//  in place of the icon, the button keeps its look and its clicks do nothing.
//  A disabled primary button turns gray, which reads as "unavailable", not
//  "working" — so callers guard the action instead of disabling the button.
//  (A hand-drawn spinner with a `repeatForever` rotation also animated its
//  position when it appeared, and drifted out of the button.)
//

import SwiftUI

struct RunButtonLabel: View {
    let title: String
    var systemImage = "play.fill"
    let isRunning: Bool
    var runningTitle = "运行中…"
    /// Idle buttons in a form row show just the title, like the other row buttons.
    var showsIconWhenIdle = true
    /// On a `.prominentAccentButton()`: the spinner follows the label colour.
    var onAccentFill = false
    var spinnerSize: ControlSize = .small

    var body: some View {
        if isRunning {
            Label {
                Text(runningTitle)
            } icon: {
                RunSpinner(onAccentFill: onAccentFill, size: spinnerSize)
            }
            .accessibilityLabel(runningTitle)
        } else if showsIconWhenIdle {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

/// The system spinner (AppKit animates it, so it costs SwiftUI nothing per
/// frame). On a primary button it takes the appearance that matches the label:
/// light on a theme fill with white text, dark on a light fill with dark text.
struct RunSpinner: View {
    var onAccentFill = false
    var size: ControlSize = .small

    @Environment(\.accentPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ProgressView()
            .controlSize(size)
            .environment(\.colorScheme, onAccentFill ? (palette.derivation.onFillIsWhite ? .dark : .light) : colorScheme)
            .accessibilityHidden(true)
    }
}
