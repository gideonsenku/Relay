//
//  AddSubscriptionSheet.swift
//  RelayMac
//
//  文件 › 添加订阅… (⌘N) and the sidebar's +: one field for the BoxJS
//  subscription link; the new subscription opens in the apps page.
//

import AppKit
import SwiftUI

struct AddSubscriptionSheet: View {
    @EnvironmentObject var boxModel: BoxJsViewModel
    @EnvironmentObject var toastManager: ToastManager
    @Environment(\.dismiss) private var dismiss

    @State private var url = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("添加订阅")
                    .font(RFont.title)
                    .foregroundStyle(RColor.text)
                Text("输入 BoxJS 订阅链接。订阅里的应用会出现在应用列表和边栏里。")
                    .font(RFont.small)
                    .foregroundStyle(RColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RTextField(prompt: "https://example.com/boxjs.json", text: $url, monospaced: true, onSubmit: add)
            HStack(spacing: 8) {
                Button("从剪贴板粘贴") {
                    if let text = NSPasteboard.general.string(forType: .string) {
                        url = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.rGhost)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }
                    .buttonStyle(.rSecondary)
                    .keyboardShortcut(.cancelAction)
                Button("添加", action: add)
                    .buttonStyle(.rPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(RColor.panel)
    }

    private var trimmed: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        guard !trimmed.isEmpty, !working else { return }
        working = true
        let target = trimmed
        Task { @MainActor in
            let before = boxModel.boxData.appsubs.count
            await boxModel.addAppSub(url: target)
            working = false
            if boxModel.boxData.appsubs.count > before {
                toastManager.showToast(message: "订阅已添加")
                AppServices.shared.nav.go(.subscription(target))
            }
            dismiss()
        }
    }
}
