import PocketAgentCore
import Testing
import UIKit
@testable import PocketAgent

@MainActor
struct RecordingSetupTests {
    private enum DownloadError: Error { case offline }

    /// What happened, held by the closures under test.
    @MainActor
    private final class Record {
        var recordings = 0
        var idleTimerChanges: [Bool] = []
        var phaseWhileDownloading: RecordingSetupMachine.Phase?
    }

    private func make(reason: SpeechUnavailableReason?) -> (RecordingSetup, FakeTranscriptSource, Record) {
        let source = FakeTranscriptSource()
        source.reason = reason
        let record = Record()
        let keepAwake = DownloadKeepAwake(
            setIdleTimerDisabled: { record.idleTimerChanges.append($0) },
            beginBackgroundTask: { _ in .invalid },
            endBackgroundTask: { _ in })
        return (RecordingSetup(keepAwake: keepAwake), source, record)
    }

    private func run(_ setup: RecordingSetup, _ source: FakeTranscriptSource, _ record: Record) async {
        setup.begin(with: source) { record.recordings += 1 }
        #expect(setup.isBusy)
        await setup.task?.value
        #expect(!setup.isBusy)
    }

    @Test func oneTapDownloadsAndRecords() async {
        let (setup, source, record) = make(reason: .assetsNotInstalled)
        source.onInstall = { source, progress in
            progress(0.5)
            record.phaseWhileDownloading = setup.machine.phase
            source.reason = nil
        }
        await run(setup, source, record)

        #expect(record.recordings == 1)
        #expect(source.installCount == 1)
        #expect(record.phaseWhileDownloading == .downloading(0.5))
        #expect(record.idleTimerChanges == [true, false])
    }

    @Test func permissionAloneNeedsNoDownload() async {
        let (setup, source, record) = make(reason: .permissionDenied)
        source.permissionGranted = false
        source.onRequestPermissions = { source in
            source.permissionGranted = true
            source.reason = nil
        }
        await run(setup, source, record)

        #expect(record.recordings == 1)
        #expect(source.installCount == 0)
    }

    @Test func refusedPermissionStopsBeforeTheDownload() async {
        let (setup, source, record) = make(reason: .assetsNotInstalled)
        source.permissionGranted = false
        await run(setup, source, record)

        #expect(record.recordings == 0)
        #expect(source.installCount == 0)
        #expect(setup.failureText == RecordingSetup.permissionRefusedText)
    }

    @Test func failedDownloadIsShownAndCanBeRetried() async {
        let (setup, source, record) = make(reason: .languageAssetsNotInstalled("中文"))
        source.onInstall = { _, _ in throw DownloadError.offline }
        await run(setup, source, record)
        #expect(record.recordings == 0)
        #expect(setup.failureText == SpeechCapture.installFailedText)
        #expect(record.idleTimerChanges == [true, false])

        source.onInstall = { source, _ in source.reason = nil }
        await run(setup, source, record)
        #expect(record.recordings == 1)
        #expect(setup.failureText == nil)
    }

    @Test func leavingTheScreenNeverOpensTheMicrophone() async {
        let (setup, source, record) = make(reason: .assetsNotInstalled)
        source.onInstall = { source, _ in
            setup.screenLeft()
            source.reason = nil
        }
        await run(setup, source, record)

        #expect(record.recordings == 0)
        #expect(source.installCount == 1)
        #expect(setup.failureText == nil)
    }

    @Test func onlyMissingDataAndPermissionCanBePrepared() {
        #expect(SpeechUnavailableReason.assetsNotInstalled.needsDownload)
        #expect(SpeechUnavailableReason.languageAssetsNotInstalled("中文").needsDownload)
        #expect(!SpeechUnavailableReason.permissionDenied.needsDownload)
        #expect(SpeechUnavailableReason.permissionDenied.canBePrepared)
        #expect(!SpeechUnavailableReason.moduleUnavailable.canBePrepared)
        #expect(!SpeechUnavailableReason.japaneseUnsupported.canBePrepared)
        #expect(!SpeechUnavailableReason.languageUnsupported("中文").canBePrepared)
    }
}
