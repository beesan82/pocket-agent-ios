/// One tap from "nothing is installed" to a running recording (ADR-070): permission, then the speech
/// data, then the recording itself. Pure state: the app performs each step and reports the result.
///
/// Permission comes first, so a refusal costs no download and the rest needs no further tap.
public struct RecordingSetupMachine: Sendable, Equatable {
    /// What still stands between the user and a recording once permission was granted.
    public enum Missing: Sendable, Equatable {
        case nothing
        case speechData
        /// Cannot be fixed by a download (e.g. the language is not supported here).
        case unusable
    }

    public enum Failure: Sendable, Equatable {
        case permissionRefused, downloadFailed
    }

    public enum Phase: Sendable, Equatable {
        case idle
        case askingPermission
        /// The fraction is nil until the system reports any progress.
        case downloading(Double?)
        case failed(Failure)
    }

    /// What the app does next.
    public enum Step: Sendable, Equatable {
        case download, record, stop
    }

    public private(set) var phase: Phase = .idle
    /// False once the user has left the screen: the microphone never opens behind their back.
    public private(set) var recordsWhenReady = false

    public init() {}

    public var isBusy: Bool {
        switch phase {
        case .askingPermission, .downloading: true
        case .idle, .failed: false
        }
    }

    /// The user's tap. False while a setup already runs.
    public mutating func begin() -> Bool {
        guard !isBusy else { return false }
        phase = .askingPermission
        recordsWhenReady = true
        return true
    }

    public mutating func permissionAnswered(granted: Bool, missing: Missing) -> Step {
        guard phase == .askingPermission else { return .stop }
        guard granted else { return fail(.permissionRefused) }
        switch missing {
        case .nothing:
            return finish()
        case .speechData:
            // Left before anything was fetched: do not start using the network now.
            guard recordsWhenReady else { return finish() }
            phase = .downloading(nil)
            return .download
        case .unusable:
            phase = .idle
            return .stop
        }
    }

    /// Never moves backwards, and ignores reports that arrive after the download has ended.
    public mutating func downloadProgressed(to fraction: Double) {
        guard case let .downloading(current) = phase, fraction.isFinite, fraction > 0 else { return }
        phase = .downloading(max(current ?? 0, min(fraction, 1)))
    }

    /// `missing` is checked again: a download that "succeeded" without installing the data has failed.
    public mutating func downloadEnded(succeeded: Bool, missing: Missing) -> Step {
        guard case .downloading = phase else { return .stop }
        guard succeeded, missing == .nothing else { return fail(.downloadFailed) }
        return finish()
    }

    /// The user left the screen, or the app locked. A running download goes on; the recording does not follow.
    public mutating func screenLeft() {
        recordsWhenReady = false
    }

    private mutating func finish() -> Step {
        let records = recordsWhenReady
        phase = .idle
        recordsWhenReady = false
        return records ? .record : .stop
    }

    private mutating func fail(_ failure: Failure) -> Step {
        phase = .failed(failure)
        recordsWhenReady = false
        return .stop
    }
}
