//
//  AssistantTranscript.swift
//  RelayMac
//
//  The conversation as the AI 助手 page and the run detail's panel show it
//  (design board "运行详情" › AI 助手): the user's questions in accent bubbles,
//  replies as Markdown on the pane, read-only tool calls as small step chips
//  (click for what was sent and returned), and writes as cards. A write waiting
//  for approval takes keyboard focus: ↩ allows it once, ⌥↩ always, esc denies.
//

import AppKit
import SwiftUI

/// Callbacks and state a row needs from the view model and the transcript.
struct AssistantRowContext {
    var resolve: (String, AssistantViewModel.ApprovalDecision) -> Void
    var retry: () -> Void
    var summary: (AssistantToolCall) -> String
    var fileURL: (AssistantFile) -> URL?
    var approvalFocus: FocusState<String?>.Binding
    /// The narrow run-detail panel.
    var compact: Bool
}

struct AssistantTranscript<Empty: View>: View {
    @ObservedObject var assistant: AssistantViewModel
    var compact = false
    @ViewBuilder var empty: () -> Empty

    @EnvironmentObject private var toastManager: ToastManager
    @FocusState private var approvalFocus: String?
    @State private var isAtBottom = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 14 : 18) {
                    if assistant.conversation.messages.isEmpty && assistant.active == nil {
                        empty()
                    }
                    ForEach(assistant.conversation.messages) { message in
                        AssistantMessageView(
                            message: message,
                            canRetry: assistant.canSend && message.id == assistant.conversation.messages.last?.id,
                            context: context
                        )
                        .equatable()
                        .id(message.id)
                    }
                    if let active = assistant.active, !active.blocks.isEmpty || active.note != nil {
                        AssistantMessageView(message: active, isStreaming: true, context: context)
                            .id("active")
                    }
                    if assistant.phase != .idle && assistant.phase != .streaming {
                        AssistantActivityRow(phase: assistant.phase)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                        .onAppear { isAtBottom = true }
                        .onDisappear { isAtBottom = false }
                }
                .padding(.horizontal, compact ? 16 : 28)
                .padding(.top, compact ? 4 : 20)
                .padding(.bottom, 12)
                .frame(maxWidth: compact ? .infinity : 780)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: assistant.active) { _, _ in
                if isAtBottom { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: assistant.conversation.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: assistant.conversation.id) { _, _ in
                DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: awaitingCallID) { _, id in
                // A write waiting for approval takes the keyboard: ↩ / ⌥↩ / esc answer it.
                if let id {
                    approvalFocus = id
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    private var awaitingCallID: String? {
        assistant.active?.toolCalls.first { $0.status == .awaitingApproval }?.id
    }

    private var context: AssistantRowContext {
        AssistantRowContext(
            resolve: { [assistant, toastManager] id, decision in
                assistant.resolveApproval(id, decision)
                if decision == .always {
                    toastManager.showToast(message: "已设为总是允许，可在 设置 › AI 助手 › 工具权限 里修改")
                }
            },
            retry: { [assistant] in assistant.retry() },
            summary: { [assistant] in assistant.approvalSummary(for: $0) },
            fileURL: { [assistant] in assistant.fileURL(for: $0) },
            approvalFocus: $approvalFocus,
            compact: compact
        )
    }
}

// MARK: - Message

struct AssistantMessageView: View, Equatable {
    let message: AssistantMessage
    var isStreaming = false
    var canRetry = false
    let context: AssistantRowContext

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.isStreaming == rhs.isStreaming && lhs.canRetry == rhs.canRetry
            && lhs.context.compact == rhs.context.compact
    }

    var body: some View {
        switch message.role {
        case .user:
            AssistantUserMessage(message: message, context: context)
        case .assistant:
            AssistantReply(message: message, isStreaming: isStreaming, canRetry: canRetry, context: context)
        }
    }
}

private struct AssistantUserMessage: View {
    let message: AssistantMessage
    let context: AssistantRowContext

    @Environment(\.accentPalette) private var palette

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                AssistantFileRow(files: message.attachments, url: context.fileURL, alignment: .trailing)
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .foregroundStyle(palette.onFill)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(palette.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.leading, context.compact ? 36 : 96)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

// MARK: - Reply

private struct AssistantReply: View {
    let message: AssistantMessage
    let isStreaming: Bool
    let canRetry: Bool
    let context: AssistantRowContext

    @State private var hovering = false
    @State private var copied = false

    /// Consecutive read-only calls share one row of chips; writes get a card each.
    private enum Segment: Identifiable {
        case text(AssistantBlock)
        case thinking(AssistantBlock)
        case steps(id: String, [AssistantToolCall])
        case card(AssistantToolCall)

        var id: String {
            switch self {
            case .text(let block), .thinking(let block): return block.id
            case .steps(let id, _): return id
            case .card(let call): return "card-\(call.id)"
            }
        }
    }

    private var segments: [Segment] {
        var out: [Segment] = []
        var steps: [AssistantToolCall] = []
        var stepsID = ""
        func flush() {
            if !steps.isEmpty { out.append(.steps(id: stepsID, steps)) }
            steps = []
        }
        for block in message.blocks {
            switch block.kind {
            case .text:
                flush()
                out.append(.text(block))
            case .thinking:
                flush()
                out.append(.thinking(block))
            case .toolCall:
                guard let call = message.toolCall(id: block.text) else { continue }
                if AssistantToolbox.info(for: call.name).requiresApproval {
                    flush()
                    out.append(.card(call))
                } else {
                    if steps.isEmpty { stepsID = block.id }
                    steps.append(call)
                }
            }
        }
        flush()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments) { segment in
                switch segment {
                case .text(let block):
                    AssistantMarkdown(text: block.text, isStreaming: isStreaming && block.id == message.blocks.last?.id)
                        .equatable()
                case .thinking(let block):
                    AssistantThinking(text: block.text, isLive: isStreaming && block.id == message.blocks.last?.id)
                case .steps(_, let calls):
                    VStack(alignment: .leading, spacing: 8) {
                        AssistantFlowLayout(spacing: 6) {
                            ForEach(calls) { AssistantStepChip(call: $0) }
                        }
                        let files = calls.compactMap { $0.status == .succeeded ? $0.file : nil }
                        if !files.isEmpty {
                            AssistantFileRow(files: files, url: context.fileURL)
                        }
                    }
                case .card(let call):
                    AssistantActionCard(call: call, context: context)
                }
            }
            if let note = message.note {
                HStack(spacing: 8) {
                    Label(note, systemImage: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if canRetry && message.isRetryable && message.error == nil {
                        Button("重试", systemImage: "arrow.clockwise", action: context.retry)
                            .controlSize(.small)
                            .help("重新发送这一步")
                    }
                }
            }
            if let error = message.error {
                errorView(error)
            }
            if !isStreaming, !message.text.isEmpty {
                footer
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering = $0 }
    }

    /// 拷贝 and the model, on hover, like Messages' tapback row.
    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                PlatformBridge.copyToPasteboard(message.text)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.plain)
            .help("拷贝这条回复的 Markdown")
            if let model = message.model, !model.isEmpty {
                Text(model)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .opacity(hovering || copied ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private func errorView(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(error)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(RunColors.errorText)

            if canRetry && message.isRetryable {
                Button("重试", systemImage: "arrow.clockwise", action: context.retry)
                    .controlSize(.small)
                    .help("重新发送出错的这一步")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RunColors.errorFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Thinking

private struct AssistantThinking: View {
    let text: String
    let isLive: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "brain")
                    Text(isLive ? "正在思考…" : "思考过程")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已收起")

            if expanded || isLive {
                Text(isLive ? String(text.suffix(600)) : text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.quaternary).frame(width: 2)
                    }
            }
        }
    }
}

// MARK: - Steps

/// A read-only call ("读取数据", "查看应用"): a chip; click for its arguments and result.
private struct AssistantStepChip: View {
    let call: AssistantToolCall
    @State private var showDetail = false

    private var info: AssistantToolbox.Info { AssistantToolbox.info(for: call.name) }

    var body: some View {
        Button {
            showDetail.toggle()
        } label: {
            HStack(spacing: 5) {
                status
                Text(info.title)
            }
            .font(.system(size: 12))
            .foregroundStyle(call.status == .failed ? AnyShapeStyle(RunColors.errorText) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.primary.opacity(0.055), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .popover(isPresented: $showDetail, arrowEdge: .bottom) {
            AssistantCallDetail(call: call)
        }
        .accessibilityLabel("\(info.title)，\(statusText)")
    }

    @ViewBuilder
    private var status: some View {
        switch call.status {
        case .pending, .running:
            ProgressView().controlSize(.mini)
        case .failed:
            Image(systemName: "xmark.circle.fill")
        case .denied, .cancelled:
            Image(systemName: "minus.circle")
        case .outcomeUnknown:
            Image(systemName: "exclamationmark.circle")
        case .succeeded, .awaitingApproval:
            Image(systemName: info.icon)
        }
    }

    private var statusText: String {
        switch call.status {
        case .pending, .running: return "正在执行"
        case .awaitingApproval: return "等待确认"
        case .succeeded: return "已完成"
        case .failed: return "出错"
        case .denied: return "已拒绝"
        case .cancelled: return "已取消"
        case .outcomeUnknown: return "结果待核实"
        }
    }

    private var helpText: String {
        let brief = AssistantToolbox.brief(for: call).map { "：\($0)" } ?? ""
        return "\(info.title)\(brief)（\(statusText)），点按查看详情"
    }
}

/// What a call sent and got back, for the chip's popover and a card's details.
struct AssistantCallDetail: View {
    let call: AssistantToolCall

    var body: some View {
        let info = AssistantToolbox.info(for: call.name)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: info.icon)
                        .foregroundStyle(.accentText)
                    Text(info.title)
                        .font(.system(size: 13, weight: .semibold))
                    Text(call.name)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                section("参数", Self.pretty(call.arguments))
                if let output = call.output {
                    section(resultTitle, Self.pretty(output))
                }
            }
            .padding(14)
        }
        .frame(width: 440)
        .frame(maxHeight: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var resultTitle: String {
        if call.status == .outcomeUnknown { return "结果待核实" }
        return call.isError ? "结果（出错）" : "结果"
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            AssistantCodeBlock(language: text.hasPrefix("{") || text.hasPrefix("[") ? "json" : nil,
                               code: text.count > 8000 ? String(text.prefix(8000)) + "\n…" : text,
                               maxLines: 14)
        }
    }

    static func pretty(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[",
              let value = try? JSONValue.parse(trimmed) else { return text.isEmpty ? "{}" : text }
        return value.prettyJSONText
    }
}

// MARK: - Writes

/// A call that changes data or runs code (design board: "修改设置 — 哔哩哔哩 ›
/// 失败重试 0 → 2"), with 拒绝 / 总是允许 / 允许一次 while it waits.
private struct AssistantActionCard: View {
    let call: AssistantToolCall
    let context: AssistantRowContext

    @EnvironmentObject private var boxModel: BoxJsViewModel
    @Environment(\.accentPalette) private var palette
    @State private var showDetail = false

    private var info: AssistantToolbox.Info { AssistantToolbox.info(for: call.name) }
    private var awaiting: Bool { call.status == .awaitingApproval }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                details
                if awaiting { buttons }
                if let file = call.file, call.status == .succeeded {
                    AssistantFileChip(file: file, url: context.fileURL(file))
                }
            }
            .padding(12)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .focusable(awaiting)
        .focused(context.approvalFocus, equals: call.id)
        .focusEffectDisabled()
        .onKeyPress(.return, phases: .down) { press in
            guard awaiting else { return .ignored }
            context.resolve(call.id, press.modifiers.contains(.option) ? .always : .once)
            return .handled
        }
        .onKeyPress(.escape, phases: .down) { _ in
            guard awaiting else { return .ignored }
            context.resolve(call.id, .deny)
            return .handled
        }
        .contextMenu {
            if awaiting {
                Button("允许一次") { context.resolve(call.id, .once) }
                Button("本次对话中都允许") { context.resolve(call.id, .conversation) }
                Button("总是允许「\(info.title)」") { context.resolve(call.id, .always) }
                Button("拒绝") { context.resolve(call.id, .deny) }
                Divider()
            }
            Button("查看参数和结果") { showDetail = true }
        }
        .popover(isPresented: $showDetail, arrowEdge: .bottom) {
            AssistantCallDetail(call: call)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(info.title)，\(stateText)")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: info.icon)
                .foregroundStyle(.accentText)
            Text(info.title)
                .fontWeight(.semibold)
            Text(stateText)
                .foregroundStyle(call.status == .failed ? AnyShapeStyle(RunColors.errorText) : AnyShapeStyle(.secondary))
            if call.status == .running {
                ProgressView().controlSize(.mini)
            }
            Spacer(minLength: 4)
            Button {
                showDetail.toggle()
            } label: {
                Image(systemName: "ellipsis.curlybraces")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("查看参数和结果")
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var stateText: String {
        switch call.status {
        case .pending: return "正在准备…"
        case .awaitingApproval: return "需要你确认"
        case .running: return "正在执行…"
        case .succeeded: return "已完成"
        case .failed: return "没有完成"
        case .denied: return "已拒绝"
        case .cancelled: return "已取消"
        case .outcomeUnknown: return "结果待核实"
        }
    }

    @ViewBuilder
    private var details: some View {
        let changes = AssistantChange.changes(for: call, boxModel: boxModel, includeOld: awaiting)
        if changes.isEmpty {
            Text(context.summary(call))
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            if call.name == "run_script_code", let code = JSONValue.toolArguments(call.arguments)?["code"]?.stringValue {
                AssistantCodeBlock(language: "javascript", code: code, highlights: call.status != .pending, maxLines: 10)
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(changes) { change in
                    AssistantFlowLayout(spacing: 7) {
                        Text(change.label)
                            .font(.system(size: 13))
                        if let old = change.old {
                            valuePill(old, struck: true)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        valuePill(change.new, struck: false)
                    }
                }
            }
        }
        if call.status == .failed || call.status == .denied || call.status == .outcomeUnknown,
           let output = call.output, !output.isEmpty {
            Text(Self.firstLine(of: output))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func valuePill(_ text: String, struck: Bool) -> some View {
        Text(text.isEmpty ? "（空）" : text)
            .font(.system(size: 12, design: .monospaced))
            .strikethrough(struck)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(struck ? RunColors.errorText : palette.softText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(struck ? RunColors.errorFill : palette.soft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .frame(maxWidth: 260, alignment: .leading)
            .help(text)
    }

    private var buttons: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Group {
                    Button("拒绝") { context.resolve(call.id, .deny) }
                        .help("拒绝 (esc)")
                    Button("总是允许") { context.resolve(call.id, .always) }
                        .help("以后「\(info.title)」不再询问 (⌥↩)，可在 设置 › AI 助手 里改回")
                }
                .tint(nil)  // neutral; only 允许一次 carries the theme colour
                ApprovalDefaultButton { context.resolve(call.id, .once) }
            }
            Text("↩ 允许一次 · ⌥↩ 总是允许 · esc 拒绝")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: context.compact ? .leading : .trailing)
        }
    }

    private static func firstLine(of text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 160 ? String(line.prefix(160)) + "…" : line
    }
}

/// 允许一次 ↩, ringed while its card has the keyboard (the card is the focusable
/// view, so its focus reaches this button through the environment).
private struct ApprovalDefaultButton: View {
    let action: () -> Void

    @Environment(\.isFocused) private var cardFocused
    @Environment(\.accentPalette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("允许一次")
                Text("↩").foregroundStyle(palette.onFillSecondary)
            }
        }
        .buttonStyle(.rPrimary)
        .help("允许一次 (↩)")
        .background {
            if cardFocused {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(RColor.focusLine, lineWidth: 1.5)
                    .padding(-3)
            }
        }
    }
}

// MARK: - Activity

struct AssistantActivityRow: View {
    let phase: AssistantViewModel.Phase

    var body: some View {
        HStack(spacing: 7) {
            switch phase {
            case .awaitingApproval:
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.accentText)
                Text("等待你的确认")
            case .runningTool(let title):
                ProgressView().controlSize(.small)
                Text("正在执行：\(title)")
            case .connecting:
                ProgressView().controlSize(.small)
                Text("正在思考…")
            case .waitingForApp:
                Label("回到 App 后继续执行工具", systemImage: "pause.circle")
            case .streaming, .idle:
                EmptyView()
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
