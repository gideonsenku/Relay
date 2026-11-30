//
//  AccentPalette.swift
//  RelayMac
//
//  Every accent-coloured surface on the Mac (selected rows, prominent buttons,
//  switches, focus rings, sidebar icons, links, badges) is derived from the one
//  colour the user picked in BoxJS (`usercfgs.color_light_primary` /
//  `color_dark_primary`). The derivation works in OKLCH, where L tracks
//  perceived lightness across hues, then nudges lightness until text reaches
//  WCAG 4.5:1 for the appearance it is drawn in. The maths is in
//  `AccentDerivation.swift`, step for step the design board "主题色算法".
//

import AppKit
import SwiftUI

/// The accent colours one appearance needs, all derived from a single hex
/// (`AccentDerivation`, the board's algorithm).
struct AccentPalette: Equatable {
    /// Fills: selected rows, prominent buttons, switches.
    let fill: Color
    /// Text and glyphs drawn on `fill`.
    let onFill: Color
    /// Secondary text on `fill`.
    let onFillSecondary: Color
    /// Accent-coloured text and icons on window and sidebar backgrounds.
    let text: Color
    /// Low-chroma tint behind badges and pressed toggles.
    let soft: Color
    /// Text drawn on `soft`.
    let softText: Color
    /// Keyboard focus ring: the fill at 45 % (the board's `fill + '73'`).
    let focusRing: Color

    let fillHex: String
    /// The derived values, for anything that needs the hex or the contrast ratios.
    let derivation: AccentDerivation

    static let fallbackLight = AccentPalette(hex: UserConfig.defaultLightPrimary, dark: false)!
    static let fallbackDark = AccentPalette(hex: UserConfig.defaultDarkPrimary, dark: true)!

    /// `nil` for an unparseable hex, so a typo in BoxJS never blacks out the UI.
    init?(hex: String, dark: Bool) {
        guard let d = AccentDerivation(hex: hex, dark: dark) else { return nil }
        let ink = Color(rgb8: OKLCH.RGB8.ink)
        derivation = d
        fill = Color(rgb8: d.fill)
        onFill = d.onFillIsWhite ? .white : ink
        onFillSecondary = d.onFillIsWhite ? .white.opacity(0.8) : ink.opacity(0.72)
        text = Color(rgb8: d.text)
        soft = Color(rgb8: d.soft)
        softText = Color(rgb8: d.softText)
        focusRing = Color(rgb8: d.fill).opacity(Double(0x73) / 255)
        fillHex = d.fill.hex
    }

    static func resolve(_ usercfgs: UserConfig?, dark: Bool) -> AccentPalette {
        let hex = usercfgs?.resolvedPrimaryHex(isDark: dark)
            ?? (dark ? UserConfig.defaultDarkPrimary : UserConfig.defaultLightPrimary)
        return AccentPalette(hex: hex, dark: dark) ?? (dark ? .fallbackDark : .fallbackLight)
    }
}

// MARK: - Environment

private struct AccentPaletteKey: EnvironmentKey {
    static let defaultValue = AccentPalette.fallbackLight
}

extension EnvironmentValues {
    var accentPalette: AccentPalette {
        get { self[AccentPaletteKey.self] }
        set { self[AccentPaletteKey.self] = newValue }
    }
}

/// Resolves the palette for the current appearance from BoxJS and installs it
/// both as the SwiftUI tint (so native controls pick it up) and in the
/// environment (for the few custom surfaces).
struct ThemedAccent: ViewModifier {
    @EnvironmentObject private var boxModel: BoxJsViewModel
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = AccentPalette.resolve(boxModel.boxData.usercfgs, dark: colorScheme == .dark)
        content
            .tint(palette.fill)
            .accentColor(palette.fill)
            .environment(\.accentPalette, palette)
    }
}

extension View {
    func themedAccent() -> some View { modifier(ThemedAccent()) }

    /// The primary action: a flat accent fill whose label colour comes from the
    /// palette, so a light theme colour (BoxJS's default yellow) gets dark text.
    func prominentAccentButton() -> some View { modifier(ProminentAccentButton()) }
}

private struct ProminentAccentButton: ViewModifier {
    @Environment(\.accentPalette) private var palette

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(palette.fill)
            .foregroundStyle(palette.onFill)
    }
}

/// Accent-coloured glyphs and text on window surfaces, readable for any theme colour.
struct AccentText: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.accentPalette.text
    }
}

extension ShapeStyle where Self == AccentText {
    static var accentText: AccentText { AccentText() }
}

private extension Color {
    init(rgb8: OKLCH.RGB8) {
        let c = rgb8.components
        self.init(.sRGB, red: c.0, green: c.1, blue: c.2, opacity: 1)
    }
}
