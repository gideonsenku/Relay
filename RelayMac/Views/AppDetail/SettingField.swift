//
//  SettingField.swift
//  RelayMac
//
//  One BoxJS setting as a row of the detail panel (方向 D): the name and its
//  description on the left, the control on the right — or, for text and long
//  option lists, under it at full width. Values are read through JSONValue's
//  web-faithful coercions and written back as text, as the web UI does (see
//  `BoxJsViewModel.saveSettings`).
//

import SwiftUI

struct SettingField: View {
    let setting: Setting
    @Binding var value: JSONValue
    /// Edited but not saved yet: a dot next to the title.
    var changed = false

    var body: some View {
        switch setting.kind {
        case .boolean:
            inline {
                Toggle(isOn: boolBinding) { EmptyView() }
                    .toggleStyle(.rSwitch)
                    .accessibilityLabel(setting.name ?? setting.id)
            }
        case .radios:
            radios
        case .selects:
            inline { select }
        case .checkboxes:
            stacked { checkboxes }
        case .number:
            inline { number }
        case .slider:
            stacked { slider }
        case .colorpicker:
            inline { color }
        case .textarea:
            stacked {
                MultilineField(prompt: setting.placeholder ?? "", text: stringBinding)
            }
        case .text:
            stacked {
                RTextField(prompt: setting.placeholder ?? "", text: stringBinding)
            }
        }
    }

    // MARK: Layouts

    private func inline<Control: View>(@ViewBuilder _ control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 16) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
            control()
                .fixedSize()
        }
    }

    private func stacked<Control: View>(@ViewBuilder _ control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            label
            control()
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(setting.name ?? setting.id)
                    .font(RFont.bodyMedium)
                    .foregroundStyle(RColor.text)
                    .help(setting.id)
                if changed {
                    ChangedDot()
                        .transition(.opacity)
                }
            }
            if let desc = setting.desc?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                Text(desc)
                    .font(RFont.caption)
                    .foregroundStyle(RColor.text2)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Controls

    private var items: [RadioItem] { setting.items ?? [] }

    /// Options plus the stored value when it isn't one of them, so the control
    /// never holds a selection it cannot show.
    private var options: [(value: String, title: String)] {
        var list = items.map { (value: $0.key, title: $0.label) }
        let current = value.wireText
        if !items.contains(where: { $0.key == current }) {
            list.insert((value: current, title: current.isEmpty ? "未选择" : current), at: 0)
        }
        return list
    }

    @ViewBuilder
    private var radios: some View {
        if items.isEmpty {
            inline { Text("没有选项").font(RFont.small).foregroundStyle(RColor.text2) }
        } else if items.count <= 3 && items.allSatisfy({ $0.label.count <= 6 }) {
            inline { RSegmented(selection: stringBinding, options: options) }
        } else if items.count <= 6 {
            stacked {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(options, id: \.value) { option in
                        RadioRow(title: option.title, isOn: value.wireText == option.value) {
                            value = .string(option.value)
                        }
                    }
                }
            }
        } else {
            inline { select }
        }
    }

    private var select: some View {
        RSelect(selection: stringBinding, options: options)
    }

    private var checkboxes: some View {
        Group {
            if items.isEmpty {
                RTextField(prompt: "用逗号分隔", text: stringBinding)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(items) { item in
                        Toggle(item.label, isOn: checkboxBinding(item.key))
                            .toggleStyle(.rCheckbox)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var number: some View {
        HStack(spacing: 4) {
            RTextField(prompt: setting.placeholder ?? "", text: stringBinding, monospaced: true, alignment: .trailing)
                .frame(width: 92)
            Button {
                numberBinding(default: 0).wrappedValue -= 1
            } label: {
                Label("减少", systemImage: "minus")
            }
            .buttonStyle(.rIcon(size: 24))
            Button {
                numberBinding(default: 0).wrappedValue += 1
            } label: {
                Label("增加", systemImage: "plus")
            }
            .buttonStyle(.rIcon(size: 24))
        }
    }

    private var slider: some View {
        HStack(spacing: 10) {
            Slider(
                value: numberBinding(default: setting.sliderRange.lowerBound),
                in: setting.sliderRange,
                step: setting.sliderStep
            )
            .controlSize(.small)
            Text(value.wireText.isEmpty ? "—" : value.wireText)
                .font(RFont.mono)
                .foregroundStyle(RColor.text2)
                .frame(minWidth: 36, alignment: .trailing)
        }
    }

    private var color: some View {
        HStack(spacing: 8) {
            RTextField(prompt: "#RRGGBB", text: stringBinding, monospaced: true)
                .frame(width: 96)
            ColorPicker("", selection: colorBinding, supportsOpacity: false)
                .labelsHidden()
        }
    }

    // MARK: Bindings

    private var stringBinding: Binding<String> {
        Binding { value.wireText } set: { value = .string($0) }
    }

    private var boolBinding: Binding<Bool> {
        Binding { value.boolValue ?? false } set: { value = .bool($0) }
    }

    private func numberBinding(default fallback: Double) -> Binding<Double> {
        Binding {
            value.numberValue ?? fallback
        } set: { newValue in
            let rounded = (newValue * 1000).rounded() / 1000
            value = .string(rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded))
        }
    }

    private func checkboxBinding(_ key: String) -> Binding<Bool> {
        Binding {
            value.listItems.contains(key)
        } set: { on in
            var selected = value.listItems
            if on {
                if !selected.contains(key) { selected.append(key) }
            } else {
                selected.removeAll { $0 == key }
            }
            // Keep the options' order, like the web UI's checkbox group.
            let ordered = items.map(\.key).filter(selected.contains) + selected.filter { key in !items.contains { $0.key == key } }
            value = .string(ordered.joined(separator: ","))
        }
    }

    private var colorBinding: Binding<Color> {
        Binding {
            guard let rgb = OKLCH.parse(value.wireText) else { return .gray }
            return Color(.sRGB, red: rgb.0, green: rgb.1, blue: rgb.2)
        } set: { newColor in
            guard let c = NSColor(newColor).usingColorSpace(.sRGB) else { return }
            value = .string(OKLCH.hex((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))))
        }
    }
}

/// The accent dot next to an edited setting's name.
private struct ChangedDot: View {
    @Environment(\.accentPalette) private var palette

    var body: some View {
        RDot(color: palette.fill, size: 6)
            .help("未保存")
            .accessibilityLabel("已修改")
    }
}

/// One option of a radio group: a ring that fills with the theme colour.
private struct RadioRow: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    @Environment(\.accentPalette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .strokeBorder(isOn ? palette.fill : RColor.off, lineWidth: isOn ? 5 : 1.5)
                    .frame(width: 16, height: 16)
                Text(title)
                    .font(RFont.small)
                    .foregroundStyle(RColor.text)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// A multi-line field with the design's chrome.
private struct MultilineField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(RColor.text2), axis: .vertical)
            .labelsHidden()
            .lineLimit(2...10)
            .font(RFont.mono)
            .focused($focused)
            .modifier(RFieldChrome(focused: focused, height: nil))
    }
}
