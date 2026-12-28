import SwiftUI

/// One small line: 「読み上げ中」 with its stop button, or why nothing is read. Empty otherwise.
struct ReadAloudStatusView: View {
    /// Shows the way to the voice model before anything was tried.
    let needsModel: Bool
    let settings: ModelSettings

    @State private var readAloud = ReadAloudController.shared
    @State private var voiceModel = ChibiModelStore.shared

    var body: some View {
        switch readAloud.state {
        case .speaking:
            HStack(spacing: 8) {
                Label("読み上げ中", systemImage: "speaker.wave.2.fill").foregroundStyle(.secondary)
                Button("止める", systemImage: "stop.fill") { readAloud.stop() }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("読み上げを止める")
            }
            .font(.caption)
        case .unavailable(.modelNotDownloaded) where voiceModel.readyDirectory == nil:
            missingModel
        case .idle where needsModel && voiceModel.readyDirectory == nil:
            missingModel
        case .unavailable(.recording):
            message(.recording)
        case .unavailable(.failed):
            message(.failed)
        case .idle, .unavailable(.modelNotDownloaded):
            EmptyView()
        }
    }

    private var missingModel: some View {
        HStack(spacing: 8) {
            message(.modelNotDownloaded)
            NavigationLink("声のモデルを入手") {
                VoiceSettingsView(settings: settings)
            }.font(.caption)
        }
    }

    private func message(_ reason: ReadAloudController.Unavailable) -> some View {
        Text(reason.userMessage).font(.caption).foregroundStyle(.secondary)
    }
}
