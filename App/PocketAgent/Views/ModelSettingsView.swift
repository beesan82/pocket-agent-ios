import PocketAgentCore
import SwiftUI

/// 設定 → モデル (FR-02 / FR-03): which model answers, the disk usage, and the translation engine.
struct ModelSettingsView: View {
    let settings: ModelSettings
    let availability: any ModelAvailabilityChecking
    let mlxStore: MLXModelStore
    let measurementLog: MeasurementLog

    @Environment(ModelDownloadFlow.self) private var downloadFlow
    @Environment(PlamoModelStore.self) private var plamoStore
    @State private var appleReason: ModelUnavailableReason?
    @State private var confirmClaude = false

    var body: some View {
        Form {
            Section {
                choiceRow(.appleLocal, title: "Apple（Apple Intelligence）")
                    .disabled(appleReason != nil)
                if let appleReason {
                    Text("使えません: \(appleReason.userMessage)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("ダウンロードモデル").font(.subheadline).foregroundStyle(.secondary)
                ForEach(MLXModelRegistry.selectable) { model in
                    DownloadModelRow(
                        model: model, flow: downloadFlow,
                        isChosen: settings.choice == .mlxLocal && mlxStore.selected == model
                    ) {
                        mlxStore.selected = model
                        settings.choice = .mlxLocal
                    }
                }
                if let message = downloadFlow.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("ローカル（端末内）")
            } footer: {
                Text("記録の要約と会議の要点は、Apple を選んでいて使える端末なら Apple、それ以外はダウンロードモデルで作ります（Claude は使いません）。ダウンロードモデルとAppleは端末内で処理し、外部へ送信しません。")
            }

            Section {
                choiceRow(.claude, title: "Claude")
                    .alert(ModelSwitchRule.confirmationTitle, isPresented: $confirmClaude) {
                        Button("Claudeに切り替える") { settings.choice = .claude }
                        Button("キャンセル", role: .cancel) {}
                    } message: {
                        Text(ModelSwitchRule.confirmationMessage)
                    }
            } header: {
                Text("クラウド")
            } footer: {
                Text("Claude選択中は、入力と会話の一部に加えて、質問に関係する日誌・会議の内容もAnthropicへ送信されます。APIキーは\(SettingsRow.cloud.place)で保存します。")
            }

            Section {
                NavigationLink {
                    MLXModelsView(store: mlxStore, measurementLog: measurementLog)
                } label: {
                    LabeledContent("モデル容量・管理", value: storageText)
                }
                .refreshesModelStorage()
            } footer: {
                Text("モデルの削除はここでできます。")
            }

            TranslationSettingsSection(measurementLog: measurementLog)
        }
        .navigationTitle(SettingsRow.model.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // If Apple local is already selected but unavailable, the choice is kept as is:
            // switching to Claude silently would send the conversation to the cloud (AT-03).
            mlxStore.refresh()
            plamoStore.refresh()
            appleReason = availability.appleLocalUnavailableReason()
        }
    }

    private var storageText: String {
        downloadFlow.storage.usage.map { "合計 " + ModelStorage.sizeText($0.totalBytes) } ?? "計算中…"
    }

    private func choiceRow(_ choice: ModelChoice, title: String) -> some View {
        Button {
            if ModelSwitchRule.needsConfirmation(from: settings.choice, to: choice) {
                confirmClaude = true
            } else {
                settings.choice = choice
            }
        } label: {
            CheckmarkRow(title: title, isChosen: settings.choice == choice)
        }
    }
}

private struct CheckmarkRow: View {
    let title: String
    let isChosen: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if isChosen {
                Image(systemName: "checkmark").foregroundStyle(.tint)
                    .accessibilityLabel("選択中")
            }
        }
    }
}

/// The engine of the bilingual meeting and the download of the PLaMo model (ADR-050).
private struct TranslationSettingsSection: View {
    let measurementLog: MeasurementLog

    @Environment(PlamoModelStore.self) private var plamoStore
    @AppStorage(TranslationEngineChoice.storageKey) private var translationEngineRaw = TranslationEngineChoice.apple.rawValue
    @State private var pendingPlamoDownload: PendingPlamoDownload?
    @State private var plamoMessage: String?
    /// Read once, when the user taps download (as in ModelDownloadFlow).
    @State private var networkProbe = NetworkCostProbe()

    private struct PendingPlamoDownload {
        let isExpensive: Bool
        let freeBytes: Int64
    }

    private var translationEngine: TranslationEngineChoice {
        TranslationEngineChoice(rawValue: translationEngineRaw) ?? .apple
    }

    var body: some View {
        Section {
            choiceRow(.apple)
            choiceRow(.plamo)
            VStack(alignment: .leading, spacing: 6) {
                Text(plamoStore.model.displayName)
                Text("約 \(ModelDownloadFlow.megabytes(plamoStore.model.fileSizeBytes))・ライセンス: \(plamoStore.model.license)")
                    .font(.caption).foregroundStyle(.secondary)
                PlamoModelStatusView(status: plamoStore.status)
            }
            switch plamoStore.status {
            case .notDownloaded, .failed:
                Button("PLaMo モデルをダウンロード") { prepareDownload() }
            case .downloading:
                Button("中断", role: .destructive) {
                    plamoStore.cancelDownload()
                    plamoMessage = nil
                }
            case .downloaded:
                EmptyView()
            }
            if let plamoMessage {
                Text(plamoMessage).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("翻訳エンジン")
        } footer: {
            Text("二言語会議の翻訳に使います。どちらも端末内で処理し、外部へ送信しません。")
        }
        .confirmationDialog(
            "ダウンロードしますか？",
            isPresented: Binding(
                get: { pendingPlamoDownload != nil }, set: { if !$0 { pendingPlamoDownload = nil } }),
            titleVisibility: .visible,
            presenting: pendingPlamoDownload
        ) { pending in
            Button("ダウンロード") { startDownload(pending) }
            Button("キャンセル", role: .cancel) {}
        } message: { pending in
            Text(confirmationText(pending))
        }
    }

    private func choiceRow(_ choice: TranslationEngineChoice) -> some View {
        Button {
            translationEngineRaw = choice.rawValue
        } label: {
            CheckmarkRow(title: choice.displayName, isChosen: translationEngine == choice)
        }
    }

    private func prepareDownload() {
        plamoMessage = nil
        // Unreadable free space is treated as zero: refuse rather than fill the disk.
        pendingPlamoDownload = PendingPlamoDownload(
            isExpensive: networkProbe.isExpensive, freeBytes: DeviceProbes.freeDiskBytes() ?? 0)
    }

    private func confirmationText(_ pending: PendingPlamoDownload) -> String {
        let model = plamoStore.model
        var lines = [
            model.displayName,
            "約 \(ModelDownloadFlow.megabytes(model.fileSizeBytes))",
            "ライセンス: \(model.license)",
            "通信が発生します",
        ]
        if pending.isExpensive { lines.append("モバイル通信中です。Wi-Fi の利用を推奨します") }
        return lines.joined(separator: "\n")
    }

    private func startDownload(_ pending: PendingPlamoDownload) {
        // The user has just confirmed (including the cellular warning), so no second confirmation.
        switch plamoStore.startDownload(freeBytes: pending.freeBytes, isExpensiveNetwork: false) {
        case .started:
            plamoMessage = nil
            measurementLog.append(
                "PLaMo モデルダウンロード開始: 約 \(ModelDownloadFlow.megabytes(plamoStore.model.fileSizeBytes))")
        case let .refusedDiskSpace(requiredBytes):
            plamoMessage = ModelUnavailableReason.insufficientDiskSpace(requiredBytes: requiredBytes).userMessage
        case .needsConfirmation:
            plamoMessage = nil
        case .busy:
            plamoMessage = "別のダウンロードが進行中です"
        }
    }
}
