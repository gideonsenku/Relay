//
//  RelayStyle.swift
//  RelayMac
//
//  Direction D's look (design canvas "Relay for Mac", page 方向 D · 自绘): a
//  quiet ground with the sidebar on it, one white panel for the page, hairline
//  borders instead of materials, and the BoxJS theme colour only on primary
//  buttons, selection and running state. Every page draws with these tokens
//  and the controls below rather than stock macOS chrome.
//

import AppKit
import SwiftUI

// MARK: - Colours

/// Neutral tokens, light and dark, straight from the design's CSS variables.
enum RColor {
    static let ground = dynamic(0xF1F1EF, 0x141416)
    static let panel = dynamic(0xFFFFFF, 0x1C1C1F)
    static let sunken = dynamic(0xF7F7F5, 0x171719)
    static let pop = dynamic(0xFFFFFF, 0x242428)
    static let line = dynamic(0x141418, 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.085)
    static let line2 = dynamic(0x141418, 0xFFFFFF, lightAlpha: 0.055, darkAlpha: 0.05)
    static let hover = dynamic(0x141418, 0xFFFFFF, lightAlpha: 0.045, darkAlpha: 0.05)
    static let press = dynamic(0x141418, 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.14)
    static let chip = dynamic(0x141418, 0xFFFFFF, lightAlpha: 0.055, darkAlpha: 0.07)
    /// A focused field's border: a stronger hairline, never the accent (that marks actions and selection).
    static let focusLine = dynamic(0x141418, 0xFFFFFF, lightAlpha: 0.26, darkAlpha: 0.28)
    static let text = dynamic(0x17171A, 0xECECEF)
    static let text2 = dynamic(0x5E5E66, 0xA1A1AA)
    static let ok = dynamic(0x18794E, 0x4CC38A)
    static let okDot = dynamic(0x22A35A, 0x3DBE7A)
    static let okSoft = dynamic(0x22A35A, 0x3DBE7A, lightAlpha: 0.12, darkAlpha: 0.16)
    static let err = dynamic(0xC42B2B, 0xFF7A7A)
    static let errDot = dynamic(0xE5484D, 0xF2555A)
    static let errSoft = dynamic(0xE5484D, 0xF2555A, lightAlpha: 0.08, darkAlpha: 0.12)
    static let warn = dynamic(0x8F5A00, 0xE8BB5C)
    static let warnSoft = dynamic(0xE0A100, 0xE8BB5C, lightAlpha: 0.12, darkAlpha: 0.12)
    static let off = dynamic(0xC5C5CA, 0x4A4A50)
    static let shadow = dynamic(0x0F0F14, 0x000000, lightAlpha: 0.16, darkAlpha: 0.55)
    static let star = Color(nsColor: NSColor(srgbRed: 0xE0 / 255, green: 0xA1 / 255, blue: 0, alpha: 1))

    static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        func color(_ hex: UInt32, _ alpha: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark, darkAlpha) : color(light, lightAlpha)
        })
    }
}

/// Type sizes the design uses; the system font (SF Pro / PingFang) at fixed points.
enum RFont {
    static let body = Font.system(size: 13)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let small = Font.system(size: 12.5)
    static let smallMedium = Font.system(size: 12.5, weight: .medium)
    static let caption = Font.system(size: 12)
    static let micro = Font.system(size: 11)
    static let pageTitle = Font.system(size: 15, weight: .semibold)
    static let title = Font.system(size: 17, weight: .semibold)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let sectionCaption = Font.system(size: 11, weight: .semibold)
}

// MARK: - Buttons

/// Flat buttons: primary (theme fill), secondary (hairline), ghost (no chrome).
struct RButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, destructive }
    var kind: Kind = .secondary
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        RButtonBody(configuration: configuration, kind: kind, height: height)
    }
}

private struct RButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: RButtonStyle.Kind
    let height: CGFloat

    @Environment(\.accentPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.system(size: 12.5, weight: kind == .primary ? .semibold : .medium))
            .lineLimit(1)
            .padding(.horizontal, kind == .primary ? 12 : 11)
            .frame(height: height)
            .foregroundStyle(foreground)
            .background(background, in: shape)
            .overlay {
                if kind == .secondary { shape.strokeBorder(RColor.line, lineWidth: 1) }
            }
            .brightness(kind == .primary && hovering && isEnabled ? 0.04 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .primary: return palette.onFill
        case .destructive: return RColor.err
        default: return RColor.text
        }
    }

    private var background: Color {
        switch kind {
        case .primary:
            return configuration.isPressed ? palette.fill.opacity(0.85) : palette.fill
        case .secondary:
            return configuration.isPressed ? RColor.press : (hovering && isEnabled ? RColor.hover : RColor.panel)
        case .ghost, .destructive:
            return configuration.isPressed ? RColor.press : (hovering && isEnabled ? RColor.hover : .clear)
        }
    }
}

/// Square icon-only button: secondary text colour, a soft fill on hover.
struct RIconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        RIconButtonBody(configuration: configuration, size: size, tint: tint)
    }
}

private struct RIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let tint: Color?

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: size >= 26 ? 14 : 12, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle(tint ?? (hovering ? RColor.text : RColor.text2))
            .background(configuration.isPressed ? RColor.press : (hovering && isEnabled ? RColor.hover : .clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension ButtonStyle where Self == RButtonStyle {
    static var rPrimary: RButtonStyle { RButtonStyle(kind: .primary) }
    static var rSecondary: RButtonStyle { RButtonStyle(kind: .secondary) }
    static var rGhost: RButtonStyle { RButtonStyle(kind: .ghost) }
    static var rDestructive: RButtonStyle { RButtonStyle(kind: .destructive) }
}

extension ButtonStyle where Self == RIconButtonStyle {
    static var rIcon: RIconButtonStyle { RIconButtonStyle() }
    static func rIcon(size: CGFloat) -> RIconButtonStyle { RIconButtonStyle(size: size) }
}

/// A filter chip in a page header: neutral pill when on.
struct RChip: View {
    let title: String
    var count: Int? = nil
    let isOn: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: isOn ? .medium : .regular))
                    .foregroundStyle(isOn || hovering ? RColor.text : RColor.text2)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(RColor.text2)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(isOn ? RColor.chip : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Underlined tabs (the detail panel's 设置 / 会话 / 脚本 …).
struct RTabBar<Tab: Hashable>: View {
    @Binding var selection: Tab
    let tabs: [(tab: Tab, title: String, count: Int?)]
    var spacing: CGFloat = 18

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(tabs, id: \.tab) { item in
                RTabButton(title: item.title, count: item.count, isOn: item.tab == selection) {
                    selection = item.tab
                }
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
    }
}

private struct RTabButton: View {
    let title: String
    let count: Int?
    let isOn: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: isOn ? .medium : .regular))
                    .foregroundStyle(isOn || hovering ? RColor.text : RColor.text2)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(RColor.text2)
                }
            }
            .frame(height: 37)
            .overlay(alignment: .bottom) {
                (isOn ? RColor.text : .clear).frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Inputs

/// The design's switch: a 34×20 track in the theme colour when on.
struct RSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        RSwitch(configuration: configuration)
    }
}

private struct RSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.accentPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            configuration.label
            Button {
                configuration.isOn.toggle()
            } label: {
                Capsule()
                    .fill(configuration.isOn ? palette.fill : RColor.press)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(.white)
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                            .frame(width: 16, height: 16)
                            .padding(2)
                    }
                    .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(configuration.isOn ? "开" : "关")
        }
    }
}

extension ToggleStyle where Self == RSwitchStyle {
    static var rSwitch: RSwitchStyle { RSwitchStyle() }
}

/// A small checkbox square, accent-filled when on.
struct RCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        RCheckbox(configuration: configuration)
    }
}

private struct RCheckbox: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.accentPalette) private var palette

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(configuration.isOn ? palette.fill : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(configuration.isOn ? palette.fill : RColor.off, lineWidth: 1.5)
                    }
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(palette.onFill)
                        }
                    }
                    .frame(width: 16, height: 16)
                configuration.label
                    .font(RFont.small)
                    .foregroundStyle(RColor.text)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "已选" : "未选")
    }
}

extension ToggleStyle where Self == RCheckboxStyle {
    static var rCheckbox: RCheckboxStyle { RCheckboxStyle() }
}

/// Options side by side on a soft track; the chosen one is a raised white pill.
struct RSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(.system(size: 12.5, weight: isOn ? .medium : .regular))
                        .foregroundStyle(isOn ? RColor.text : RColor.text2)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background {
                            if isOn {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(RColor.panel)
                                    .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RColor.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Border for a text field drawn `.plain`. Focus only firms up the hairline: no
/// system focus ring or glow on Relay's fields.
struct RFieldChrome: ViewModifier {
    var focused: Bool
    var height: CGFloat? = 28

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        content
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .font(RFont.small)
            .padding(.horizontal, 9)
            .padding(.vertical, height == nil ? 6 : 0)
            .frame(height: height)
            .background(RColor.panel, in: shape)
            .overlay(shape.strokeBorder(focused ? RColor.focusLine : RColor.line, lineWidth: 1))
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// A one-line field with the design's chrome.
struct RTextField: View {
    let prompt: String
    @Binding var text: String
    var monospaced = false
    var alignment: TextAlignment = .leading
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(RColor.text2))
            .labelsHidden()
            .font(monospaced ? RFont.mono : RFont.small)
            .multilineTextAlignment(alignment)
            .focused($focused)
            .onSubmit(onSubmit)
            .modifier(RFieldChrome(focused: focused))
    }
}

/// The soft search field in page headers.
struct RSearchField: View {
    let prompt: String
    @Binding var text: String
    var width: CGFloat? = 200
    var focus: FocusState<Bool>.Binding? = nil
    var trailing: String? = nil
    /// ⌘F focuses this field (off where a log should get ⌘F instead).
    var takesFind = true

    @FocusState private var ownFocus: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(RColor.text2)
            field
            if let trailing, !text.isEmpty {
                Text(trailing)
                    .font(RFont.micro)
                    .foregroundStyle(RColor.text2)
                    .monospacedDigit()
            }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(RColor.text2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
            }
        }
        .padding(.horizontal, 9)
        .frame(width: width, height: 28)
        .background(RColor.chip, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .focusedSceneValue(\.pageSearch, takesFind ? PageSearchContext(focus: focusField) : nil)
    }

    private func focusField() {
        if let focus { focus.wrappedValue = true } else { ownFocus = true }
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField("", text: $text, prompt: Text(prompt).foregroundStyle(RColor.text2))
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .labelsHidden()
            .font(RFont.small)
        if let focus {
            base.focused(focus)
        } else {
            base.focused($ownFocus)
        }
    }
}

/// A Menu that looks like a field with a chevron (the design's select).
struct RSelect<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var minWidth: CGFloat = 128

    var body: some View {
        Menu {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.value == selection }?.title ?? "未选择")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(RColor.text2)
            }
            .padding(.horizontal, 9)
            .frame(minWidth: minWidth, maxWidth: 260)
            .frame(height: 28)
            .background(RColor.panel, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: - Small pieces

/// A key cap: ⌘K, esc, ↩.
struct RKbd: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(RColor.text2)
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 18)
            .background(RColor.chip, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

struct RDot: View {
    let color: Color
    var size: CGFloat = 7

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

/// "订阅", "今天": small grey section captions.
struct RCaption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(RFont.sectionCaption)
            .foregroundStyle(RColor.text2)
            .kerning(0.2)
    }
}

/// A page's top bar inside the panel: title, meta, then whatever the page adds.
struct RPageHeader<Trailing: View>: View {
    let title: String
    var meta: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(RFont.pageTitle)
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                if let meta, !meta.isEmpty {
                    Text(meta)
                        .font(RFont.small)
                        .foregroundStyle(RColor.text2)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            trailing
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .frame(height: 52)
        .overlay(alignment: .bottom) { RColor.line2.frame(height: 1) }
    }
}

/// Floating bars (batch actions, unsaved changes): the pop surface with a soft shadow.
struct RFloatingBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .padding(.vertical, 5)
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .background(RColor.pop, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
            .shadow(color: RColor.shadow, radius: 16, y: 8)
    }
}

extension View {
    /// Rows and nav items: a soft fill under the pointer, the accent tint when selected.
    func rHoverBackground(selected: Bool = false, selectedFill: Color? = nil, radius: CGFloat = 8) -> some View {
        modifier(RHoverBackground(selected: selected, selectedFill: selectedFill, radius: radius))
    }

    /// The bordered card used for lists inside a page (sessions, keys, logs).
    func rCard(radius: CGFloat = 10, fill: Color = RColor.panel) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
    }
}

private struct RHoverBackground: ViewModifier {
    let selected: Bool
    let selectedFill: Color?
    let radius: CGFloat

    @Environment(\.accentPalette) private var palette
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        if selected { return selectedFill ?? palette.fill.opacity(0.1) }
        return hovering ? RColor.hover : .clear
    }
}

/// Selected-row tint: the theme colour at 10 % (20 % in dark mode), as in the design.
struct RSelectionTint {
    static func fill(_ palette: AccentPalette, dark: Bool) -> Color {
        palette.fill.opacity(dark ? 0.2 : 0.1)
    }
}
