import Testing
@testable import PocketAgentCore

struct RecordingSetupMachineTests {
    private func downloading() -> RecordingSetupMachine {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        _ = machine.permissionAnswered(granted: true, missing: .speechData)
        return machine
    }

    @Test func oneTapLeadsToTheRecording() {
        var machine = RecordingSetupMachine()
        #expect(machine.phase == .idle)
        #expect(machine.begin())
        #expect(machine.phase == .askingPermission)
        #expect(machine.permissionAnswered(granted: true, missing: .speechData) == .download)
        #expect(machine.phase == .downloading(nil))
        machine.downloadProgressed(to: 0.4)
        #expect(machine.phase == .downloading(0.4))
        #expect(machine.downloadEnded(succeeded: true, missing: .nothing) == .record)
        #expect(machine.phase == .idle)
    }

    @Test func onlyPermissionMissingRecordsWithoutDownload() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        #expect(machine.permissionAnswered(granted: true, missing: .nothing) == .record)
        #expect(!machine.isBusy)
    }

    @Test func refusedPermissionDownloadsNothing() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        #expect(machine.permissionAnswered(granted: false, missing: .speechData) == .stop)
        #expect(machine.phase == .failed(.permissionRefused))
    }

    @Test func unusableLanguageStops() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        #expect(machine.permissionAnswered(granted: true, missing: .unusable) == .stop)
        #expect(machine.phase == .idle)
    }

    @Test func secondTapIsIgnoredWhileBusy() {
        var machine = RecordingSetupMachine()
        #expect(machine.begin())
        #expect(!machine.begin())
        machine = downloading()
        #expect(!machine.begin())
        #expect(machine.phase == .downloading(nil))
    }

    @Test func progressIsClampedAndNeverGoesBack() {
        var machine = downloading()
        machine.downloadProgressed(to: 0)
        machine.downloadProgressed(to: .nan)
        #expect(machine.phase == .downloading(nil))
        machine.downloadProgressed(to: 0.5)
        machine.downloadProgressed(to: 0.3)
        #expect(machine.phase == .downloading(0.5))
        machine.downloadProgressed(to: 1.7)
        #expect(machine.phase == .downloading(1))
    }

    @Test func lateProgressIsIgnored() {
        var machine = downloading()
        _ = machine.downloadEnded(succeeded: true, missing: .nothing)
        machine.downloadProgressed(to: 0.9)
        #expect(machine.phase == .idle)
    }

    @Test func failedDownloadCanBeRetried() {
        var machine = downloading()
        #expect(machine.downloadEnded(succeeded: false, missing: .speechData) == .stop)
        #expect(machine.phase == .failed(.downloadFailed))
        #expect(machine.begin())
        #expect(machine.permissionAnswered(granted: true, missing: .speechData) == .download)
    }

    @Test func downloadWithoutDataCountsAsFailed() {
        var machine = downloading()
        #expect(machine.downloadEnded(succeeded: true, missing: .speechData) == .stop)
        #expect(machine.phase == .failed(.downloadFailed))
    }

    @Test func leavingTheScreenKeepsTheDownloadButNotTheRecording() {
        var machine = downloading()
        machine.screenLeft()
        #expect(machine.isBusy)
        #expect(machine.downloadEnded(succeeded: true, missing: .nothing) == .stop)
        #expect(machine.phase == .idle)
    }

    @Test func leavingWhileAskingStartsNoDownload() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        machine.screenLeft()
        #expect(machine.permissionAnswered(granted: true, missing: .speechData) == .stop)
        #expect(machine.phase == .idle)
    }
}
