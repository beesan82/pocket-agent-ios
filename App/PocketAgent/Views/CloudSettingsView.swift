import PocketAgentCore
import SwiftUI

/// 設定 → クラウド (FR-09): the Claude API key (Keychain only) and the model ID.
struct CloudSettingsView: View {
    @Bindable var settings: ModelSettings
    let credentials: any CredentialStore

    @State private var keyInput = ""
    @State private var hasKey = false
    @State private var keyStatus: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("APIキーの状態", value: hasKey ? "保存済み" : "未保存")
                SecureField("APIキーを貼り付け", text: $keyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存") { saveKey() }
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("削除", role: .destructive) { deleteKey() }
                    .disabled(!hasKey)
                if let keyStatus {
                    Text(keyStatus).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Claude の APIキー")
            } footer: {
                Text("キーはこの端末のKeychainにのみ保存され、画面には再表示されません。保存しただけでは何も送信されません。Claude を使うには、\(SettingsRow.model.place)で選びます。")
            }

            Section("Claude モデルID") {
                TextField("Claude モデルID", text: $settings.claudeModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .navigationTitle(SettingsRow.cloud.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { refresh() }
    }

    private func refresh() {
        do {
            hasKey = try credentials.readAPIKey()?.isEmpty == false
        } catch {
            hasKey = false
            keyStatus = "キーの読み出しに失敗しました"
        }
    }

    private func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try credentials.saveAPIKey(key)
            keyInput = ""
            hasKey = true
            keyStatus = "保存しました"
        } catch {
            keyStatus = "保存に失敗しました"
        }
    }

    private func deleteKey() {
        do {
            try credentials.deleteAPIKey()
            hasKey = false
            keyStatus = "削除しました"
        } catch {
            keyStatus = "削除に失敗しました"
        }
    }
}
