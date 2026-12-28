import PocketAgentCore
import SwiftUI

/// 設定 → 声: the voice model, without a detour through the validation screen (ADR-070).
struct VoiceSettingsView: View {
    @Bindable var settings: ModelSettings
    @State private var voiceModel = ChibiModelStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("チャットの返答を読み上げる", isOn: $settings.readsReplies)
                Picker("声", selection: $settings.readAloudVoice) {
                    ForEach(ChibiVoice.allCases) { voice in
                        Text(voice.rawValue).tag(voice)
                    }
                }
            } header: {
                Text("読み上げ")
            } footer: {
                Text("消音時は自動で読み上げません。返答や記録の要約の読み上げボタンを押すと、消音時も声が出ます。")
            }
            Section {
                LabeledContent("chibi-tts", value: "約 \(ModelStorage.sizeText(ChibiModelPins.totalBytes))")
                if voiceModel.busy {
                    ProgressView("処理中")
                    Button("中断", role: .destructive) { voiceModel.cancelDownload() }
                } else if voiceModel.installedDirectory != nil {
                    Text("ダウンロード済み")
                } else {
                    Text("未ダウンロード")
                    Button("ダウンロード") { voiceModel.startDownload() }
                }
                if let message = voiceModel.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("声のモデル")
            } footer: {
                Text("声は端末内で作り、外部へ送信しません。ダウンロードには通信が発生します。削除は\(SettingsRow.model.place)の「モデル容量・管理」でできます。")
            }
        }
        .navigationTitle(SettingsRow.voice.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { voiceModel.refresh() }
    }
}
