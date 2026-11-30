//
//  SettingField.swift
//  RelayMac
//
//  One BoxJS setting as a native grouped-form row. Values are read through
//  JSONValue's web-faithful coercions and written back as text, as the web UI
//  does (see `BoxJsViewModel.saveSettings`).
//

import SwiftUI

struct SettingField: View {
    let setting: Setting
    @Binding var value: JSONValue
    /// Edited but not saved yet: "已修改" next to the title.
    var changed = false

    var body: some View {
        switch setting.kind {
        case .boolean:
            Toggle(isOn: boolBinding) { label }
                .toggleStyle(.switch)
        case .radios:
            radios
        case .selects:
            menuPicker
        case .checkboxes:
            checkboxes
        case .number:
            number
        case .slider:
            slider
        case .colorpicker:
            color
        case .textarea:
            // Multi-line values read better full width under their title.
            VStack(alignment: .leading, spacing: 6) {
                title
                if let desc = setting.desc?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TextField("", text: stringBinding, prompt: prompt, axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...10)
                    .font(.body.monospaced())
            }
        case .text:
            LabeledContent {
                TextField("", text: stringBinding, prompt: prompt)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 160, idealWidth: 280, maxWidth: 300)
            } label: { label }
        }
    }

    // MARK: Rows

    private var items: [RadioItem] { setting.items ?? [] }

    @ViewBuilder
    private var radios: some View {
        if items.isEmpty {
            LabeledContent { Text("没有选项").foregroundStyle(.tertiary) } label: { label }
        } else if items.count <= 4 && items.allSatisfy({ $0.label.count <= 8 }) {
            Picker(selection: stringBinding) {
                unmatchedOption
                ForEach(items) { Text($0.label).tag($0.key) }
            } label: { label }
            .pickerStyle(.segmented)
            .tint(nil)  // neutral selection; the theme tint is for switches and primary buttons
        } else if items.count <= 8 {
            Picker(selection: stringBinding) {
                unmatchedOption
                ForEach(items) { Text($0.label).tag($0.key) }
            } label: { label }
            .pickerStyle(.radioGroup)
        } else {
            menuPicker
        }
    }

    private var menuPicker: some View {
        Picker(selection: stringBinding) {
            unmatchedOption
            ForEach(items) { Text($0.label).tag($0.key) }
        } label: { label }
        .pickerStyle(.menu)
    }

    /// A stored value outside the options gets an entry of its own, so the picker
    /// never holds a selection it cannot show.
    @ViewBuilder
    private var unmatchedOption: some View {
        let current = value.wireText
        if !items.contains(where: { $0.key == current }) {
            Text(current.isEmpty ? "未选择" : current).tag(current)
        }
    }

    @ViewBuilder
    private var checkboxes: some View {
        if items.count > 6 {
            // A long option list reads better as a grid under the title than as a column.
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    title
                    if let desc = setting.desc?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        Toggle(item.label, isOn: checkboxBinding(item.key))
                            .toggleStyle(.checkbox)
                            .lineLimit(1)
                    }
                }
            }
        } else {
            checkboxColumn
        }
    }

    private var checkboxColumn: some View {
        LabeledContent {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    Toggle(item.label, isOn: checkboxBinding(item.key))
                        .toggleStyle(.checkbox)
                }
                if items.isEmpty {
                    TextField("", text: stringBinding, prompt: Text("用逗号分隔"))
                        .labelsHidden()
                }
            }
        } label: { label }
    }

    private var number: some View {
        LabeledContent {
            HStack(spacing: 6) {
                TextField("", text: stringBinding, prompt: prompt)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 110)
                Stepper("", value: numberBinding(default: 0), step: 1)
                    .labelsHidden()
            }
        } label: { label }
    }

    private var slider: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Slider(
                    value: numberBinding(default: setting.sliderRange.lowerBound),
                    in: setting.sliderRange,
                    step: setting.sliderStep
                )
                .frame(minWidth: 160, maxWidth: 260)
                Text(value.wireText.isEmpty ? "—" : value.wireText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .trailing)
            }
        } label: { label }
    }

    private var color: some View {
        LabeledContent {
            HStack(spacing: 8) {
                TextField("", text: stringBinding, prompt: Text("#RRGGBB"))
                    .labelsHidden()
                    .font(.body.monospaced())
                    .frame(width: 100)
                ColorPicker("", selection: colorBinding, supportsOpacity: false)
                    .labelsHidden()
            }
        } label: { label }
    }

    /// Title plus description: a form renders the second view as the subtitle.
    @ViewBuilder
    private var label: some View {
        title
        if let desc = setting.desc?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            Text(desc)
        }
    }

    private var title: some View {
        HStack(spacing: 6) {
            Text(setting.name ?? setting.id)
                .help(setting.id)
            if changed {
                AppDetailBadge(text: "已修改")
                    .transition(.opacity)
            }
        }
    }

    private var prompt: Text? {
        guard let placeholder = setting.placeholder, !placeholder.isEmpty else { return nil }
        return Text(placeholder)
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
