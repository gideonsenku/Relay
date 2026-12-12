//
//  AssistantMessageViews.swift
//  Relay
//
//  Rows of the assistant chat: user bubbles, assistant replies (Markdown, thinking,
//  tool calls with their approval panel), notes and errors.
//

import SwiftUI
import UIKit

// MARK: - Row

struct AssistantMessageRow: View, Equatable {
    let message: AssistantMessage
    var isStreaming = false
    /// Offer a retry on this row's error (only the last row).
    var canRetry = false
    var actions: AssistantRowActions

    static func == (lhs: AssistantMessageRow, rhs: AssistantMessageRow) -> Bool {
        lhs.message == rhs.message && lhs.isStreaming == rhs.isStreaming && lhs.canRetry == rhs.canRetry
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    AssistantSentAttachments(files: message.attachments, url: actions.fileURL)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if !message.text.isEmpty {
                    UserBubble(text: message.text)
                }
            }
        case .assistant:
            AssistantReplyView(message: message, isStreaming: isStreaming, canRetry: canRetry, actions: actions)
        }
    }
}

/// Callbacks from a row into the view model.
struct AssistantRowActions {
    /// The answer on an approval card, by call id.
    var resolve: (String, AssistantViewModel.ApprovalDecision) -> Void = { _, _ in }
    var retry: () -> Void = {}
    var summary: (AssistantToolCall) -> String = { AssistantToolbox.info(for: $0.name).title }
    /// Where a file of this conversation is on disk.
    var fileURL: (AssistantFile) -> URL? = { _ in nil }
}

// MARK: - User

private struct UserBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(.system(size: 15))
                .foregroundColor(.onAccent)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.accent)
                )
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = text
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                }
        }
    }
}

// MARK: - Assistant

private struct AssistantReplyView: View {
    let message: AssistantMessage
    let isStreaming: Bool
    let canRetry: Bool
    let actions: AssistantRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(message.blocks) { block in
                blockView(block)
            }
            if let note = message.note ?? (message.pendingResponse == nil ? nil : "后台回复可继续接收") {
                VStack(alignment: .leading, spacing: 8) {
                    Label(note, systemImage: "info.circle")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    if canRetry && message.isRetryable && message.error == nil {
                        retryButton(tint: .accent, fill: Color.accent.opacity(0.12))
                    }
                }
            }
            if let error = message.error {
                errorView(error)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.bgCard)
        )
        .contextMenu {
            if !message.text.isEmpty {
                Button {
                    UIPasteboard.general.string = message.text
                } label: {
                    Label("复制回复", systemImage: "doc.on.doc")
                }
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: AssistantBlock) -> some View {
        switch block.kind {
        case .text:
            MarkdownView(text: block.text, isStreaming: isStreaming && block.id == message.blocks.last?.id)
                .equatable()
        case .thinking:
            ThinkingView(text: block.text, isLive: isStreaming && block.id == message.blocks.last?.id)
        case .toolCall:
            if let call = message.toolCall(id: block.text) {
                ToolCallCard(call: call, actions: actions)
            }
        }
    }

    private func errorView(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(error)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundColor(.accentRed)

            if canRetry && message.isRetryable {
                retryButton(tint: .accentRed, fill: Color.accentRed.opacity(0.12))
            }
        }
    }

    private func retryButton(tint: Color, fill: Color) -> some View {
        Button(action: actions.retry) {
            Label(message.pendingCancellation != nil ? "重试取消" : message.hasContinuation ? "继续" : "重试",
                  systemImage: "arrow.clockwise")
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(fill))
        }
        .buttonStyle(.plain)
        .foregroundColor(tint)
    }
}

// MARK: - Thinking

private struct ThinkingView: View {
    let text: String
    let isLive: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                    Text(isLive ? "正在思考…" : "思考过程")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isLive ? "正在思考" : "思考过程")
            .accessibilityValue(expanded ? "已展开" : "已收起")

            if expanded || isLive {
                Text(isLive ? String(text.suffix(600)) : text)
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 2)
                    }
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - Tool call

private struct ToolCallCard: View {
    let call: AssistantToolCall
    let actions: AssistantRowActions
    @State private var expanded = false

    private var info: AssistantToolbox.Info { AssistantToolbox.info(for: call.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                header
            }
            .buttonStyle(.plain)

            if call.status == .awaitingApproval {
                approvalPanel
            }
            if let file = call.file, call.status == .succeeded {
                AssistantFileCard(file: file, url: actions.fileURL(file))
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }
            if expanded {
                details
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.bgMuted.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(call.status == .awaitingApproval ? Color.accent.opacity(0.6) : Color.clear, lineWidth: 1)
        )
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: info.icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.accent)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accent.opacity(0.12)))

            VStack(alignment: .leading, spacing: 1) {
                Text(info.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.textPrimary)
                if let brief = AssistantToolbox.brief(for: call), !brief.isEmpty {
                    Text(brief)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 6)
            statusView
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary.opacity(0.6))
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var statusView: some View {
        switch call.status {
        case .pending, .running:
            ProgressView().scaleEffect(0.7)
        case .awaitingApproval:
            Text("待确认")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.accent)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundColor(.accentRed)
        case .denied:
            Text("已拒绝").font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
        case .cancelled:
            Text("已取消").font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
        case .outcomeUnknown:
            Text("结果待核实").font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
        }
    }

    private var approvalPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(actions.summary(call))
                .font(.system(size: 13))
                .foregroundColor(.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                approvalButton("拒绝", decision: .deny, fill: Color.primary.opacity(0.08), text: .textPrimary)
                approvalButton("允许一次", decision: .once, fill: .accent, text: .onAccent)
                approvalButton("总是允许", decision: .always, fill: Color.accent.opacity(0.15), text: .accent)
            }
            Button {
                actions.resolve(call.id, .conversation)
            } label: {
                Text("本次对话中都允许")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private func approvalButton(_ title: String, decision: AssistantViewModel.ApprovalDecision,
                                fill: Color, text: Color) -> some View {
        Button {
            actions.resolve(call.id, decision)
        } label: {
            Text(title)
                .font(.system(size: 14, weight: decision == .once ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Capsule().fill(fill))
        }
        .buttonStyle(.plain)
        .foregroundColor(text)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            detail(title: "参数", text: Self.pretty(call.arguments))
            if let output = call.output {
                detail(title: resultTitle, text: Self.pretty(output))
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private var resultTitle: String {
        if call.status == .outcomeUnknown { return "结果待核实" }
        return call.isError ? "结果（出错）" : "结果"
    }

    private func detail(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            CodeBlockView(language: text.hasPrefix("{") || text.hasPrefix("[") ? "json" : nil,
                          code: text.count > 8000 ? String(text.prefix(8000)) + "\n…" : text)
        }
    }

    private static func pretty(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[",
              let value = try? JSONValue.parse(trimmed) else { return text.isEmpty ? "{}" : text }
        return value.prettyJSONText
    }
}

// MARK: - Activity

struct AssistantActivityView: View {
    let phase: AssistantViewModel.Phase

    var body: some View {
        HStack(spacing: 8) {
            switch phase {
            case .awaitingApproval:
                Image(systemName: "hand.raised.fill").foregroundColor(.accent)
                Text("等待你的确认")
            case .runningTool(let title):
                ProgressView().scaleEffect(0.75)
                Text("正在执行：\(title)")
            case .connecting:
                TypingDots()
                Text("正在思考")
            case .waitingForApp:
                Label("回到 App 后继续执行工具", systemImage: "pause.circle")
            case .streaming, .idle:
                EmptyView()
            }
        }
        .font(.system(size: 12))
        .foregroundColor(.secondary)
        .padding(.horizontal, 4)
    }
}

private struct TypingDots: View {
    @State private var animate = false

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3) { index in
                Circle()
                    .frame(width: 5, height: 5)
                    .opacity(animate ? 1 : 0.3)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(index) * 0.15), value: animate)
            }
        }
        .onAppear { animate = true }
    }
}
