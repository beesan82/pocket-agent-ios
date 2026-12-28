import PocketAgentCore
import SwiftUI

/// 設定 → 開発者: the switch, and behind it the validation screens and the log upload (ADR-070).
struct DeveloperSettingsView: View {
    @Bindable var developer: DeveloperSettings
    let tokenStore: any CredentialStore
    let mlxStore: MLXModelStore
    let mlxRuntime: MLXRuntime
    let measurementLog: MeasurementLog

    @State private var tokenInput = ""
    @State private var hasToken = false
    @State private var tokenStatus: String?

    private var validationEntries: [ValidationEntry] {
        ValidationEntry.visible(developerMode: developer.isEnabled)
    }

    var body: some View {
        Form {
            Section {
                Toggle("開発者モード", isOn: $developer.isEnabled)
                    .onChange(of: developer.isEnabled) { _, enabled in
                        if !enabled { tokenInput = "" }
                    }
            } footer: {
                Text("オンにすると、検証画面と測定ログの送信先が出ます。")
            }

            if !validationEntries.isEmpty {
                Section("検証") {
                    ForEach(validationEntries) { entry in
                        NavigationLink(entry.title) { screen(for: entry) }
                    }
                }
            }

            if developer.isEnabled { uploadSection }
        }
        .navigationTitle(SettingsRow.developer.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { hasToken = (try? tokenStore.readAPIKey())?.isEmpty == false }
    }

    @ViewBuilder
    private func screen(for entry: ValidationEntry) -> some View {
        switch entry {
        case .gemmaIrodori:
            GemmaIrodoriValidationView(store: mlxStore, runtime: mlxRuntime, log: measurementLog)
        case .mlx:
            MLXValidationView(measurementLog: measurementLog, developer: developer, tokenStore: tokenStore)
        }
    }

    private var uploadSection: some View {
        Section {
            SecureField("GitHub トークン", text: $tokenInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("保存") { saveToken() }
                .disabled(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("削除", role: .destructive) { deleteToken() }
                .disabled(!hasToken)
            LabeledContent("トークン", value: hasToken ? "保存済み" : "未保存")
            if let tokenStatus {
                Text(tokenStatus).font(.footnote).foregroundStyle(.secondary)
            }
            TextField("送信先リポジトリ", text: $developer.repository)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !DeveloperSettings.isValidRepository(developer.repository) {
                Text(UploadFailure.invalidRepository.userMessage)
                    .font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("測定ログの送信")
        } footer: {
            Text("測定ログを、あなたが送信ボタンを押したときだけ、この非公開リポジトリの Issue として送ります。ログは件数・字数・所要時間などの測定値だけで、話した内容や要約の本文は含みません。トークンは端末の Keychain にだけ保存されます。")
        }
    }

    private func saveToken() {
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try tokenStore.saveAPIKey(token)
            tokenInput = ""
            hasToken = true
            tokenStatus = "保存しました"
        } catch {
            tokenStatus = "保存に失敗しました"
        }
    }

    private func deleteToken() {
        do {
            try tokenStore.deleteAPIKey()
            hasToken = false
            tokenStatus = "削除しました"
        } catch {
            tokenStatus = "削除に失敗しました"
        }
    }
}
