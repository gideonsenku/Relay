//
//  QuickPanelView.swift
//  RelayMac
//
//  The panel's content (design board "快速面板"): search row with the Relay
//  badge, 收藏 / 操作 (or 应用 / 操作 while searching) in 48 pt rows, and a
//  footer with how to summon it and the keys. Keys are handled by the panel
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
        }
        .frame(width: QuickPanelMetrics.width, height: height)
        .glassEffect(.regular, in: .rect(cornerRadius: QuickPanelMetrics.cornerRadius))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .onAppear { fieldFocused = true }
        .onChange(of: model.focusToken) { _, _ in fieldFocused = true }
        .onChange(of: height) { _, newHeight in
            QuickPanelController.shared.fit(height: newHeight)
        }
    }

    /// Glyphs and rules use the plain system colours: vibrant `.secondary`
    /// symbols and `Divider` on glass can drop out (they vanish in window snapshots).
    private static let glyphColor = Color(nsColor: .secondaryLabelColor)

    private var separator: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
    }

    private var searchRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17))
                .foregroundStyle(Self.glyphColor)
                .frame(width: 20, height: 20)
            TextField(model.isAsking ? "问 AI 助手…" : "搜索应用和操作…", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 20))
                .focused($fieldFocused)
            Text(model.isAsking ? "AI 助手" : "Relay")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.softText)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(palette.soft, in: Capsule())
        }
        .padding(.horizontal, 18)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                    .font(.system(size: 11))
                    .foregroundStyle(Self.glyphColor)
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
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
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
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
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
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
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
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(secondaryStyle)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 12) {
                ForEach(hints, id: \.self) { Text($0) }
            }
            .font(.system(size: 12))
            .foregroundStyle(secondaryStyle)
            .fixedSize()
        }
        .foregroundStyle(selected ? AnyShapeStyle(palette.onFill) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .frame(height: QuickPanelMetrics.rowHeight)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.fill)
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
            AppIconView(app: app, size: 30, isDark: IconDarkness.isDark(colorScheme: colorScheme))
        case .action(let action):
            Image(systemName: action.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? palette.onFill : palette.softText)
                .frame(width: 30, height: 30)
                .background(selected ? Color.white.opacity(0.18) : palette.soft,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var secondaryStyle: AnyShapeStyle {
        selected ? AnyShapeStyle(palette.onFillSecondary) : AnyShapeStyle(.secondary)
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
