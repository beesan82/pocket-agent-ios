import Observation
import PocketAgentCore

/// Drives `RecordingSetupMachine` with a real capture: one tap asks for permission, downloads the
/// speech data and starts the recording (ADR-070). Used by the journal, the chat and the meeting.
@MainActor
@Observable
final class RecordingSetup {
    static let permissionRefusedText = "マイクか音声認識が許可されていません。iPhoneの「設定」アプリで許可してください。"

    private(set) var machine = RecordingSetupMachine()
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private let keepAwake: DownloadKeepAwake

    init(keepAwake: DownloadKeepAwake = .shared) {
        self.keepAwake = keepAwake
    }

    var isBusy: Bool { machine.isBusy }

    var failureText: String? {
        switch machine.phase {
        case .failed(.permissionRefused): Self.permissionRefusedText
        case .failed(.downloadFailed): SpeechCapture.installFailedText
        case .idle, .askingPermission, .downloading: nil
        }
    }

    /// Call only from a user tap that said a download follows. `record` runs once everything is in
    /// place, unless the user has left the screen meanwhile.
    func begin(with source: any TranscriptSource, record: @escaping @MainActor () -> Void) {
        guard machine.begin() else { return }
        task = Task {
            await source.requestPermissions()
            var step = machine.permissionAnswered(
                granted: source.permissionGranted, missing: Self.missing(source.reason))
            if step == .download {
                step = await download(source)
            }
            if step == .record { record() }
        }
    }

    /// Leaving the screen, locking or backgrounding the app: a download may finish, nothing is recorded.
    func screenLeft() {
        machine.screenLeft()
    }

    private func download(_ source: any TranscriptSource) async -> RecordingSetupMachine.Step {
        // The screen turning off would lock the app and end the setup half way (ADR-063).
        keepAwake.acquire()
        defer { keepAwake.release() }
        var succeeded = true
        do {
            try await source.installAssets { [weak self] fraction in
                self?.machine.downloadProgressed(to: fraction)
            }
        } catch {
            succeeded = false
        }
        return machine.downloadEnded(succeeded: succeeded, missing: Self.missing(source.reason))
    }

    private static func missing(_ reason: SpeechUnavailableReason?) -> RecordingSetupMachine.Missing {
        guard let reason else { return .nothing }
        return reason.needsDownload ? .speechData : .unusable
    }
}
