//
//  QuickPanelView.swift
//  RelayMac
//
//  The panel's content (方向 D "命令面板"): search row with the Relay badge,
//  收藏 / 操作 (or 应用 / 操作 while searching) in 44 pt rows on the pop
//  surface, and a footer with how to summon it and the keys. Keys are handled by the panel
//  itself (`QuickPanelModel.handle`), so composing Chinese in the field keeps
//  ↩ and esc for the input method.
//

import SwiftUI

struct QuickPanelView: View {
    @ObservedObject var model: QuickPanelModel

    // The model reads these through `AppServices`; observing them here redraws
    // the rows when favourites, the catalog or a run's result change.
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var catalog: AppCatalog
    @ObservedObject private var runs = RunHistory.shared
    @ObservedObject private var hotKeys = HotKeyCenter.shared
    @Environment(\.accentPalette) private var palette
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let sections = model.sections()
        let height = QuickPanelMetrics.panelHeight(for: sections)
        VStack(spacing: 0) {
            searchRow
                .frame(height: QuickPanelMetrics.searchHeight)
            separator
            QuickPanelList(model: model, sections: sections)
                .frame(maxHeight: .infinity)
            separator
            footer
                .frame(height: QuickPanelMetrics.footerHeight)
                .background(RColor.sunken)
        }
        .frame(width: QuickPanelMetrics.width, height: height)
        .background(RColor.pop, in: RoundedRectangle(cornerRadius: QuickPanelMetrics.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: QuickPanelMetrics.cornerRadius, style: .continuous).strokeBorder(RColor.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: QuickPanelMetrics.cornerRadius, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .onAppear { fieldFocused = true }
        .onChange(of: model.focusToken) { _, _ in fieldFocused = true }
        .onChange(of: height) { _, newHeight in
            QuickPanelController.shared.fit(height: newHeight)
        }
    }

    private var separator: some View {
        RColor.line2.frame(height: 1)
    }

    private var searchRow: some View {
        HStack(spacing: 12) {
            Image(systemName: model.isAsking ? "sparkles" : "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(model.isAsking ? palette.text : RColor.text2)
                .frame(width: 20, height: 20)
            TextField("", text: $model.query,
                      prompt: Text(model.isAsking ? "问 AI 助手…" : "搜索应用、运行脚本或执行操作…").foregroundStyle(RColor.text2))
                .focusEffectDisabled()
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .foregroundStyle(RColor.text)
                .focused($fieldFocused)
            Text(model.isAsking ? "AI 助手" : "Relay")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(RColor.text2)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(RColor.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.horizontal, 16)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                    .font(.system(size: 11))
                Text(summonHint)
            }
            .fixedSize()
            Spacer(minLength: 0)
            Text(model.footerStatus ?? (model.isAsking
                                        ? "↩ 或 ⇥ 交给 AI 助手 · esc 关闭"
                                        : "↑↓ 选择 · ↩ 打开 · ⌘↩ 运行 · ⌘1–9 直接运行 · ⇥ 问 AI · esc 关闭"))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(RFont.caption)
        .foregroundStyle(RColor.text2)
        .padding(.horizontal, 16)
    }

    private var summonHint: String {
        if let combo = hotKeys.combos[.quickPanel], hotKeys.problems[.quickPanel] == nil {
            return "在任何应用里按 \(combo.display) 唤起"
        }
        return "在 Relay 里按 ⌘K 唤起"
    }
}

// MARK: - List

private struct QuickPanelList: View {
    @ObservedObject var model: QuickPanelModel
    let sections: [QuickPanelSection]

    var body: some View {
        let entries = Self.entries(for: sections)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { section in
                        Text(section.title)
                            .font(RFont.sectionCaption)
                            .foregroundStyle(RColor.text2)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 4)
                            .frame(maxWidth: .infinity, alignment: .bottomLeading)
                            .frame(height: QuickPanelMetrics.headerHeight, alignment: .bottomLeading)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in
                            QuickPanelRow(item: row.item, appNumber: row.appNumber, selected: row.index == model.selection)
                                .id(row.item.id)
                                .onTapGesture {
                                    model.activate(row.index, run: NSEvent.modifierFlags.contains(.command))
                                }
                                .onContinuousHover { phase in
                                    if case .active = phase { model.hover(row.index) }
                                }
                        }
                    }
                    if entries.isEmpty {
                        Text(model.isAsking ? "输入问题，按 ↩ 交给 AI 助手" : "没有匹配的应用或操作。按 ⇥ 把问题交给 AI 助手。")
                            .font(RFont.body)
                            .foregroundStyle(RColor.text2)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: QuickPanelMetrics.emptyHeight)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, QuickPanelMetrics.listTopPadding)
                .padding(.bottom, QuickPanelMetrics.listBottomPadding)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.selection) { _, index in
                if let row = entries.flatMap(\.rows).first(where: { $0.index == index }) {
                    proxy.scrollTo(row.item.id)
                }
            }
        }
    }

    struct Row: Identifiable {
        let item: QuickPanelItem
        let index: Int
        /// 1… for app rows, the n of ⌘n.
        let appNumber: Int?
        var id: String { item.id }
    }

    struct Entry: Identifiable {
        let title: String
        let rows: [Row]
        var id: String { title }
    }

    static func entries(for sections: [QuickPanelSection]) -> [Entry] {
        var index = 0
        var appNumber = 0
        return sections.map { section in
            Entry(title: section.title, rows: section.items.map { item in
                defer { index += 1 }
                if case .app = item {
                    appNumber += 1
                    return Row(item: item, index: index, appNumber: appNumber)
                }
                return Row(item: item, index: index, appNumber: nil)
            })
        }
    }
}

// MARK: - Row

private struct QuickPanelRow: View {
    let item: QuickPanelItem
    let appNumber: Int?
    let selected: Bool

    @EnvironmentObject var catalog: AppCatalog
    @ObservedObject private var runs = RunHistory.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accentPalette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(RColor.text)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(RFont.caption)
                        .foregroundStyle(RColor.text2)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                ForEach(hints, id: \.self) { Text($0) }
            }
            .font(RFont.caption)
            .foregroundStyle(RColor.text2)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: QuickPanelMetrics.rowHeight)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(RSelectionTint.fill(palette, dark: colorScheme == .dark))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var leading: some View {
        switch item {
        case .app(let app):
            AppIconView(app: app, size: 28, isDark: IconDarkness.isDark(colorScheme: colorScheme))
        case .action(let action):
            Image(systemName: action.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? palette.text : RColor.text2)
                .frame(width: 28, height: 28)
                .background(RColor.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var title: String {
        switch item {
        case .app(let app): return app.name
        case .action(let action): return action.title
        }
    }

    /// Apps: subscription · last run from Relay. Actions: what they do.
    private var subtitle: String {
        switch item {
        case .app(let app):
            var parts: [String] = []
            if let group = catalog.groupNameByApp[app.id] ?? (app.author.isEmpty ? nil : app.author) {
                parts.append(group)
            }
            if runs.queuedAppIDs.contains(app.id) {
                parts.append("等待运行…")
            } else if let record = runs.last(appId: app.id) {
                parts.append(record.isRunning ? "正在运行…" : "\(record.shortTime) \(record.failed ? "运行失败" : "运行成功")")
            }
            return parts.joined(separator: " · ")
        case .action(let action):
            return action.subtitle
        }
    }

    private var hints: [String] {
        switch item {
        case .app(let app):
            if selected {
                return RunHistory.primaryScript(of: app) == nil ? ["↩ 打开"] : ["↩ 打开", "⌘↩ 运行"]
            }
            if let appNumber, appNumber <= 9 { return ["⌘\(appNumber)"] }
            return []
        case .action(let action):
            if selected { return [action.id == QuickPanelModel.askActionID ? "⇥ 或 ↩" : "↩"] }
            return action.shortcut.map { [$0.display] } ?? []
        }
    }
}
