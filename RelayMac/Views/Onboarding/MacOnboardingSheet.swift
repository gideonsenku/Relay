//
//  MacOnboardingSheet.swift
//  RelayMac
//

import SwiftUI

struct MacOnboardingSheet: View {
    @EnvironmentObject var apiManager: ApiManager
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var boxModel: BoxJsViewModel

    @State private var inputURL: String = ""
    @State private var isValidating: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            Divider()
            form
            MacBoxJSInstallGuide()
            Divider()
            localOption
            Spacer(minLength: 0)
            footer
        }
        .padding(32)
        .frame(width: 560)
        .frame(minHeight: 420)
        .background(.regularMaterial)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("欢迎使用 Relay")
                .font(.largeTitle).bold()
            Text("输入代理工具里 BoxJS 的地址（Loon / Surge / Shadowrocket / Quantumult X 等），或者不用代理工具，让 BoxJS 直接在这台 Mac 上运行。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("服务器地址")
                .font(.subheadline).bold()
            TextField("http://192.168.1.100:9090/box", text: $inputURL)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .disableAutocorrection(true)
                .onSubmit(save)

            if let err = errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else {
                Text("可留空使用默认地址 \(ApiManager.defaultAPIURL)，也可以稍后在偏好设置里修改。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Local mode: BoxJS inside Relay, no proxy tool.
    private var localOption: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text("不用代理工具")
                    .font(.subheadline).bold()
                Text("订阅、数据和脚本都在这台 Mac 上，之后可以从手机上的 BoxJS 导入数据。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("在这台 Mac 上运行") { DataSource.useLocal() }
                .buttonStyle(.bordered)
        }
    }

    private var footer: some View {
        HStack {
            Button("使用默认地址") {
                inputURL = ApiManager.defaultAPIURL
                save()
            }
            .buttonStyle(.bordered)

            Spacer()

            Button {
                save()
            } label: {
                if isValidating {
                    ProgressView().controlSize(.small)
                } else {
                    Text("保存并继续")
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.rPrimary)
            .disabled(inputURL.trimmingCharacters(in: .whitespaces).isEmpty || isValidating)
        }
    }

    private func save() {
        let trimmed = inputURL.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        guard URL(string: trimmed) != nil else {
            errorMessage = "地址格式不合法"
            return
        }
        errorMessage = nil
        isValidating = true
        apiManager.apiUrl = trimmed
        boxModel.fetchData()
        isValidating = false
    }
}
