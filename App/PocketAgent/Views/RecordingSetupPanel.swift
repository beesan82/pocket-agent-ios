import PocketAgentCore
import SwiftUI

/// What stands between the user and a recording, and the one button that gets it out of the way
/// (ADR-070). Empty when nothing is missing.
struct RecordingSetupPanel: View {
    let setup: RecordingSetup
    let reason: SpeechUnavailableReason?
    /// What starts afterwards: 録音 or 会議.
    var subject = "録音"
    /// A recording could not start now anyway (e.g. another one is open).
    var isBlocked = false
    let begin: () -> Void

    var body: some View {
        switch setup.machine.phase {
        case .askingPermission:
            ProgressView("マイクと音声認識の許可を確認しています…").font(.footnote)
        case let .downloading(fraction):
            VStack(alignment: .leading, spacing: 4) {
                if let fraction {
                    ProgressView(value: fraction) {
                        Text("音声認識データをダウンロード中 \(Int(fraction * 100))%")
                    }
                } else {
                    ProgressView("音声認識データをダウンロード中…")
                }
                if setup.machine.recordsWhenReady {
                    Text("終わると、そのまま\(subject)を始めます。").foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
        case .idle, .failed:
            if let reason {
                VStack(alignment: .leading, spacing: 8) {
                    if let failure = setup.failureText {
                        Text(failure).foregroundStyle(.red)
                    } else {
                        Text(reason.userMessage).foregroundStyle(.secondary)
                    }
                    if reason.canBePrepared {
                        Button(
                            reason.needsDownload ? "ダウンロードして\(subject)を始める" : "許可して\(subject)を始める",
                            action: begin)
                            .buttonStyle(.bordered)
                            .disabled(isBlocked)
                    }
                }
                .font(.footnote)
            }
        }
    }
}

extension View {
    /// The microphone button carries no word about a download, so tapping it asks first.
    func recordingSetupDialog(
        isPresented: Binding<Bool>, languages: String, subject: String = "録音", begin: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            "\(languages)の音声認識データをダウンロードして、\(subject)を始めますか？（通信が発生します）",
            isPresented: isPresented, titleVisibility: .visible
        ) {
            Button("ダウンロードして始める", action: begin)
            Button("キャンセル", role: .cancel) {}
        }
    }

    /// Whoever leaves this screen, or the app, does not find the microphone open later.
    func endsRecordingSetup(_ setup: RecordingSetup) -> some View {
        modifier(EndsRecordingSetup(setup: setup))
    }
}

private struct EndsRecordingSetup: ViewModifier {
    let setup: RecordingSetup
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onDisappear { setup.screenLeft() }
            .onAppLock { setup.screenLeft() }
            // Also with the app lock off. Not `.inactive`: the permission prompt causes that.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { setup.screenLeft() }
            }
    }
}
