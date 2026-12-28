import PocketAgentCore
import Testing

struct AppLockMachineTests {
    private func opened() -> AppLockMachine {
        var machine = AppLockMachine(setting: .on)
        _ = machine.beginAuthentication()
        machine.finishAuthentication(succeeded: true)
        return machine
    }

    @Test func launchFollowsTheSetting() {
        #expect(AppLockMachine(setting: .on).phase == .locked)
        #expect(AppLockMachine(setting: .off).phase == .open)
        #expect(AppLockMachine(setting: .undecided).phase == .choosing)
        #expect(AppLockMachine(setting: .undecided).isLocked)
    }

    /// Launched before the phone's first unlock: not a way around the lock.
    @Test func anUnreadableSettingCountsAsOn() {
        var machine = AppLockMachine(setting: .unreadable)
        #expect(machine.phase == .locked)
        #expect(machine.locksOnLeaving)
        machine.reread(.unreadable)
        #expect(machine.phase == .locked)
        machine.reread(.off)
        #expect(machine.phase == .open)
    }

    @Test func rereadNeverReplacesAKnownSetting() {
        var machine = AppLockMachine(setting: .on)
        machine.reread(.off)
        #expect(machine.setting == .on)
        #expect(machine.phase == .locked)
    }

    @Test func onlyASuccessOpens() {
        var machine = AppLockMachine(setting: .on)
        let started = machine.beginAuthentication()
        #expect(started)
        #expect(machine.phase == .authenticating)
        #expect(machine.isLocked)
        let startedWhileAuthenticating = machine.beginAuthentication()
        #expect(!startedWhileAuthenticating)  // one at a time
        machine.finishAuthentication(succeeded: false)
        #expect(machine.phase == .locked)

        let retried = machine.beginAuthentication()
        #expect(retried)
        machine.finishAuthentication(succeeded: true)
        #expect(machine.phase == .open)
    }

    @Test func aResultNobodyAskedForDoesNotOpen() {
        var machine = AppLockMachine(setting: .on)
        machine.finishAuthentication(succeeded: true)
        #expect(machine.phase == .locked)
    }

    /// Closing the system prompt makes the app active again; that must not bring the prompt back.
    @Test func asksByItselfOncePerReturn() {
        var machine = AppLockMachine(setting: .on)
        #expect(machine.shouldPrompt)
        _ = machine.beginAuthentication()
        machine.finishAuthentication(succeeded: false)
        #expect(!machine.shouldPrompt)
        machine.didEnterBackground()
        #expect(machine.shouldPrompt)
    }

    @Test func leavingLocksAgain() {
        var machine = opened()
        machine.didEnterBackground()
        #expect(machine.phase == .locked)
        #expect(machine.shouldPrompt)
    }

    @Test func leavingWithTheLockOffKeepsItOpen() {
        var machine = AppLockMachine(setting: .off)
        machine.didEnterBackground()
        #expect(machine.phase == .open)
        #expect(!machine.shouldPrompt)
    }

    @Test func aSuccessFromBeforeLeavingDoesNotOpen() {
        var machine = AppLockMachine(setting: .on)
        _ = machine.beginAuthentication()
        machine.didEnterBackground()
        machine.finishAuthentication(succeeded: true)
        #expect(machine.phase == .locked)
        #expect(machine.shouldPrompt)

        _ = machine.beginAuthentication()
        machine.finishAuthentication(succeeded: true)
        #expect(machine.phase == .open)
    }

    @Test func theFirstChoiceOpensAndIsKept() {
        var on = AppLockMachine(setting: .undecided)
        on.didEnterBackground()
        #expect(on.phase == .choosing)
        on.choose(lockOn: true)
        #expect(on.phase == .open)
        on.didEnterBackground()
        #expect(on.phase == .locked)

        var off = AppLockMachine(setting: .undecided)
        off.choose(lockOn: false)
        off.didEnterBackground()
        #expect(off.phase == .open)
    }

    @Test func theSettingCannotChangeWhileLocked() {
        var machine = AppLockMachine(setting: .on)
        machine.choose(lockOn: false)
        #expect(machine.setting == .on)
        #expect(machine.phase == .locked)
    }

    @Test func turningTheLockOffLater() {
        var machine = opened()
        machine.choose(lockOn: false)
        machine.didEnterBackground()
        #expect(machine.phase == .open)
    }
}
