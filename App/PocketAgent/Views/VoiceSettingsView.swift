import PocketAgentCore
import SwiftUI

/// 設定 → 声: the voice model, without a detour through the validation screen (ADR-070).
/// The read-aloud switch and the choice of the voice (ADR-067, PR #39) belong here once merged.
struct VoiceSettingsView: View {
    @State private var voiceModel = ChibiModelStore.shared

    var body: some View {
        Form {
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
                Text("声は端末内で作り、外部へ送信しません。ダウンロードには通信が発生します。今のところ、声を使うのは開発者モードの検証画面だけです。削除は\(SettingsRow.model.place)の「モデル容量・管理」でできます。")
            }
        }
        .navigationTitle(SettingsRow.voice.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { voiceModel.refresh() }
    }
}
