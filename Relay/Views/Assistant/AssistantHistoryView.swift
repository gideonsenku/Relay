//
//  AssistantHistoryView.swift
//  Relay
//
//  Saved assistant conversations: open, delete, clear.
//

import SwiftUI

struct AssistantHistoryView: View {
    @ObservedObject var assistant: AssistantViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    var body: some View {
        neboxNavigationContainer {
            Group {
                if assistant.history.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary.opacity(0.5))
                        Text("还没有历史对话")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(assistant.history) { item in
                            Button {
                                assistant.open(item.id)
                                dismiss()
                            } label: {
                                row(item)
                            }
                            .contextMenu {
                                Button {
                                    export(item)
                                } label: {
                                    Label("导出为 Markdown", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) {
                                    assistant.delete(item.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { assistant.history[$0].id }
                            for id in ids { assistant.delete(id) }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("历史对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            assistant.newConversation()
                            dismiss()
                        } label: {
                            Label("新对话", systemImage: "square.and.pencil")
                        }
                        .disabled(assistant.isRunning)
                        Button {
                            export(assistant.conversation)
                        } label: {
                            Label("导出当前对话", systemImage: "square.and.arrow.up")
                        }
                        .disabled(assistant.conversation.messages.isEmpty)
                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            Label("清空全部", systemImage: "trash")
                        }
                        .disabled(assistant.history.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .confirmationDialog("清空全部历史对话？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { assistant.deleteAll() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后无法恢复")
            }
        }
    }

    private func export(_ item: AssistantConversation) {
        let text = item.markdown(toolTitle: { AssistantToolbox.info(for: $0).title })
        FilePresenter.share(text: text, named: "\(item.title).md")
    }

    private func row(_ item: AssistantConversation) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 15, weight: item.id == assistant.conversation.id ? .semibold : .regular))
                    .foregroundColor(.textPrimary)
                    .lineLimit(1)
                Text(preview(item))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Self.relative.localizedString(for: item.updatedAt, relativeTo: Date()))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func preview(_ item: AssistantConversation) -> String {
        let answer = item.messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text
        let text = answer ?? item.messages.first?.text ?? ""
        return text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
