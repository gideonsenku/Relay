//
//  AssistantPermissionsView.swift
//  Relay
//
//  Per-tool approval: ask each time, always allow, or always deny. "总是允许" on an
//  approval card in the chat lands here too, so this is also the record of what the
//  assistant may do without asking.
//

import SwiftUI

struct AssistantPermissionsView: View {
    @ObservedObject private var settings = AssistantSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(AssistantToolbox.approvalToolNames, id: \.self) { tool in
                    AssistantPermissionRow(
                        tool: tool,
                        grant: settings.toolPermissions[tool],
                        selection: Binding(
                            get: { settings.permission(for: tool) },
                            set: { settings.setPermission($0, for: tool) }
                        )
                    )
                }
            } header: {
                Text("需要确认的操作")
            } footer: {
                Text("「每次询问」时，助手会先在对话里请你确认，可以选择允许一次、总是允许或拒绝。「运行代码」执行的是助手自己写的脚本，建议保持每次询问。\n查看、搜索、读取数据，以及收藏、刷新订阅、创建备份、导出文件不需要确认。")
            }

            Section {
                Button(role: .destructive) {
                    settings.resetPermissions()
                } label: {
                    Text("全部恢复为每次询问")
                }
                .disabled(settings.toolPermissions.isEmpty)
            }
        }
        .navigationTitle("工具权限")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AssistantPermissionRow: View {
    let tool: String
    let grant: AssistantToolGrant?
    @Binding var selection: AssistantToolPermission

    private var info: AssistantToolbox.Info { AssistantToolbox.info(for: tool) }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: info.icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.accent)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accent.opacity(0.12)))

            VStack(alignment: .leading, spacing: 2) {
                Text(info.title)
                    .font(.system(size: 15))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Picker(info.title, selection: $selection) {
                ForEach(AssistantToolPermission.allCases) { permission in
                    Text(permission.title).tag(permission)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(color)
            .accessibilityIdentifier("assistant.permission.\(tool)")
        }
        .padding(.vertical, 2)
    }

    private var color: Color {
        switch selection {
        case .ask: return .secondary
        case .allow: return .accent
        case .deny: return .accentRed
        }
    }

    /// What the tool does, and when a standing decision was made.
    private var subtitle: String {
        var text = Self.purpose[tool] ?? tool
        if let grant {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.setLocalizedDateFormatFromTemplate("MMMd HH:mm")
            text += " · \(formatter.string(from: grant.date)) 设置"
        }
        return text
    }

    private static let purpose: [String: String] = [
        "save_data": "写入或清空 BoxJS 数据",
        "update_app_settings": "修改应用的设置项",
        "run_app_script": "运行应用自带的脚本",
        "run_script_code": "运行助手编写的 JavaScript",
        "add_subscription": "添加应用订阅",
        "apply_session": "切换到应用的某个会话",
    ]
}
