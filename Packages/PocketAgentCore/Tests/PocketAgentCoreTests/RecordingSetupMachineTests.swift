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
        let started = machine.begin()
        #expect(started)
        #expect(machine.phase == .askingPermission)
        let permissionStep = machine.permissionAnswered(granted: true, missing: .speechData)
        #expect(permissionStep == .download)
        #expect(machine.phase == .downloading(nil))
        machine.downloadProgressed(to: 0.4)
        #expect(machine.phase == .downloading(0.4))
        let downloadStep = machine.downloadEnded(succeeded: true, missing: .nothing)
        #expect(downloadStep == .record)
        #expect(machine.phase == .idle)
    }

    @Test func onlyPermissionMissingRecordsWithoutDownload() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        let permissionStep = machine.permissionAnswered(granted: true, missing: .nothing)
        #expect(permissionStep == .record)
        #expect(!machine.isBusy)
    }

    @Test func refusedPermissionDownloadsNothing() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        let permissionStep = machine.permissionAnswered(granted: false, missing: .speechData)
        #expect(permissionStep == .stop)
        #expect(machine.phase == .failed(.permissionRefused))
    }

    @Test func unusableLanguageStops() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        let permissionStep = machine.permissionAnswered(granted: true, missing: .unusable)
        #expect(permissionStep == .stop)
        #expect(machine.phase == .idle)
    }

    @Test func secondTapIsIgnoredWhileBusy() {
        var machine = RecordingSetupMachine()
        let started = machine.begin()
        #expect(started)
        let startedWhileAsking = machine.begin()
        #expect(!startedWhileAsking)
        machine = downloading()
        let startedWhileDownloading = machine.begin()
        #expect(!startedWhileDownloading)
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
        let downloadStep = machine.downloadEnded(succeeded: false, missing: .speechData)
        #expect(downloadStep == .stop)
        #expect(machine.phase == .failed(.downloadFailed))
        let retried = machine.begin()
        #expect(retried)
        let permissionStep = machine.permissionAnswered(granted: true, missing: .speechData)
        #expect(permissionStep == .download)
    }

    @Test func downloadWithoutDataCountsAsFailed() {
        var machine = downloading()
        let downloadStep = machine.downloadEnded(succeeded: true, missing: .speechData)
        #expect(downloadStep == .stop)
        #expect(machine.phase == .failed(.downloadFailed))
    }

    @Test func leavingTheScreenKeepsTheDownloadButNotTheRecording() {
        var machine = downloading()
        machine.screenLeft()
        #expect(machine.isBusy)
        let downloadStep = machine.downloadEnded(succeeded: true, missing: .nothing)
        #expect(downloadStep == .stop)
        #expect(machine.phase == .idle)
    }

    @Test func leavingWhileAskingStartsNoDownload() {
        var machine = RecordingSetupMachine()
        _ = machine.begin()
        machine.screenLeft()
        let permissionStep = machine.permissionAnswered(granted: true, missing: .speechData)
        #expect(permissionStep == .stop)
        #expect(machine.phase == .idle)
    }
}
