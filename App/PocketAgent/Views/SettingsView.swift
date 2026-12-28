import PocketAgentCore
import SwiftUI

/// Settings as one table of five rows that fits one screen (ADR-070). Everything else is one level
/// down; `SettingsRow` decides the rows, their order and the values shown.
struct SettingsView: View {
    let settings: ModelSettings
    let credentials: any CredentialStore
    let availability: any ModelAvailabilityChecking
    let mlxStore: MLXModelStore
    let mlxRuntime: MLXRuntime
    let measurementLog: MeasurementLog
    let developer: DeveloperSettings
    let tokenStore: any CredentialStore
    let journal: any JournalStore

    @Environment(AppLockController.self) private var lock
    @State private var voiceModel = ChibiModelStore.shared
    @State private var hasKey = false

    private var state: SettingsState {
        SettingsState(
            choice: settings.choice, downloadedModelName: mlxStore.selected.displayName,
            hasVoiceModel: voiceModel.installedDirectory != nil, isLockOn: lock.isEnabled,
            hasAPIKey: hasKey, isDeveloperModeOn: developer.isEnabled)
    }

    var body: some View {
        Form {
            ForEach(SettingsRow.allCases) { row in
                NavigationLink {
                    screen(for: row)
                } label: {
                    LabeledContent {
                        Text(row.value(for: state)).lineLimit(1)
                    } label: {
                        Label(row.title, systemImage: row.systemImage)
                    }
                }
            }
        }
        // Scrolls only when very large text needs it.
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
        // Also on the way back from a screen that changed the key.
        .onAppear {
            voiceModel.refresh()
            hasKey = (try? credentials.readAPIKey())?.isEmpty == false
        }
    }

    /// Also opened directly from the chat, when the chosen model is not downloaded.
    var modelScreen: ModelSettingsView {
        ModelSettingsView(
            settings: settings, availability: availability, mlxStore: mlxStore, measurementLog: measurementLog)
    }

    @ViewBuilder
    private func screen(for row: SettingsRow) -> some View {
        switch row {
        case .model:
            modelScreen
        case .voice:
            VoiceSettingsView(settings: settings)
        case .vault:
            VaultSettingsView(
                credentials: credentials, tokenStore: tokenStore, journal: journal,
                measurementLog: measurementLog, developer: developer)
        case .cloud:
            CloudSettingsView(settings: settings, credentials: credentials)
        case .developer:
            DeveloperSettingsView(
                developer: developer, tokenStore: tokenStore, mlxStore: mlxStore, mlxRuntime: mlxRuntime,
                measurementLog: measurementLog)
        }
    }
}

private extension SettingsRow {
    var systemImage: String {
        switch self {
        case .model: "cpu"
        case .voice: "speaker.wave.2"
        case .vault: "lock"
        case .cloud: "cloud"
        case .developer: "hammer"
        }
    }
}
