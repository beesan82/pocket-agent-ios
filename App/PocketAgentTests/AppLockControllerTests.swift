import Foundation
import PocketAgentCore
import Testing
import UIKit
@testable import PocketAgent

@MainActor
private final class FakeAuthenticator: OwnerAuthenticating {
    var result = OwnerAuthResult.success
    /// Stays open, like a Face ID prompt, until `finish` or `cancel`.
    var holds = false
    private(set) var calls = 0
    private var waiting: CheckedContinuation<OwnerAuthResult, Never>?

    func authenticate(reason _: String) async -> OwnerAuthResult {
        calls += 1
        guard holds else { return result }
        return await withCheckedContinuation { waiting = $0 }
    }

    func finish(_ result: OwnerAuthResult) {
        waiting?.resume(returning: result)
        waiting = nil
    }

    func cancel() { finish(.failed) }
}

@MainActor
private final class FakeCover: AppLockCovering {
    var works = true
    private(set) var isShown = false

    func show() -> Bool {
        isShown = works
        return works
    }

    func hide() { isShown = false }
}

/// The Keychain while the phone has not been unlocked yet, or refusing a save.
private final class SwitchableStore: CredentialStore, @unchecked Sendable {
    struct Failure: Error {}
    var value: String?
    var readFails = false
    var saveFails = false

    init(_ value: String?) { self.value = value }

    func readAPIKey() throws -> String? {
        if readFails { throw Failure() }
        return value
    }

    func saveAPIKey(_ apiKey: String) throws {
        if saveFails { throw Failure() }
        value = apiKey
    }

    func deleteAPIKey() throws { value = nil }
}

@MainActor
struct AppLockControllerTests {
    private let center = NotificationCenter()
    private let authenticator = FakeAuthenticator()
    private let cover = FakeCover()

    private func make(_ store: SwitchableStore) -> AppLockController {
        let lock = AppLockController(store: store, authenticator: authenticator, notificationCenter: center)
        lock.cover = cover
        return lock
    }

    private func activate(_ lock: AppLockController) async {
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await lock.promptTask?.value
    }

    private func leave() {
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    @Test func aLockedLaunchShowsContentOnlyAfterSuccess() async {
        let lock = make(SwitchableStore("on"))
        #expect(lock.isLocked)
        #expect(!lock.contentOpened)

        authenticator.result = .failed
        await activate(lock)
        #expect(!lock.contentOpened)
        #expect(lock.message == AppLockController.failedText)

        authenticator.result = .success
        await lock.unlock()
        #expect(lock.contentOpened)
        #expect(!lock.isLocked)
        #expect(lock.message == nil)
    }

    /// Closing the system prompt makes the app active again.
    @Test func aRefusedPromptIsNotReopenedByItself() async {
        let lock = make(SwitchableStore("on"))
        authenticator.result = .failed
        await activate(lock)
        await activate(lock)
        #expect(authenticator.calls == 1)
    }

    @Test func leavingCoversTheContentAtOnceAndReturningAsks() async {
        let lock = make(SwitchableStore("on"))
        await activate(lock)
        #expect(!cover.isShown)

        leave()
        #expect(lock.isLocked)
        #expect(cover.isShown)
        #expect(lock.contentOpened)  // kept behind the cover: unsent text and open screens survive

        await activate(lock)
        #expect(!lock.isLocked)
        #expect(!cover.isShown)
        #expect(authenticator.calls == 2)
    }

    @Test func withoutACoverTheContentIsDropped() async {
        let lock = make(SwitchableStore("on"))
        await activate(lock)
        cover.works = false
        leave()
        #expect(!lock.contentOpened)
    }

    @Test func leavingDuringThePromptAsksAgainOnReturn() async {
        let lock = make(SwitchableStore("on"))
        authenticator.holds = true
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        while authenticator.calls == 0 { await Task.yield() }
        let first = lock.promptTask
        leave()
        await first?.value
        #expect(lock.isLocked)
        #expect(lock.message == nil)

        authenticator.holds = false
        await activate(lock)
        #expect(!lock.isLocked)
        #expect(authenticator.calls == 2)
    }

    /// No passcode on the phone: said so, never let through.
    @Test func aPhoneThatCannotAuthenticateStaysLocked() async {
        let lock = make(SwitchableStore("on"))
        authenticator.result = .unavailable
        await activate(lock)
        #expect(lock.isLocked)
        #expect(!lock.contentOpened)
        #expect(lock.message == AppLockController.unavailableText)
    }

    @Test func anUnreadableSettingIsNotTheFirstLaunch() async {
        let store = SwitchableStore("on")
        store.readFails = true
        let lock = make(store)
        #expect(lock.phase == .locked)
        store.readFails = false
        authenticator.result = .failed
        await activate(lock)
        #expect(lock.phase == .locked)
        #expect(lock.isEnabled)
    }

    @Test func theFirstLaunchAsksAndRemembersTheLock() async {
        let store = SwitchableStore(nil)
        let lock = make(store)
        await activate(lock)
        #expect(lock.phase == .choosing)
        #expect(!lock.contentOpened)
        #expect(authenticator.calls == 0)  // no Face ID before the user has said yes

        authenticator.result = .unavailable
        await lock.answerFirstChoice(lockOn: true)
        #expect(lock.phase == .choosing)
        #expect(store.value == nil)
        #expect(lock.message == AppLockController.unavailableText)

        authenticator.result = .success
        await lock.answerFirstChoice(lockOn: true)
        #expect(lock.contentOpened)
        #expect(store.value == "on")
        #expect(make(store).isLocked)
    }

    @Test func theFirstLaunchCanGoOnWithoutALock() async {
        let store = SwitchableStore(nil)
        let lock = make(store)
        await activate(lock)
        await lock.answerFirstChoice(lockOn: false)
        #expect(lock.contentOpened)
        #expect(authenticator.calls == 0)
        leave()
        #expect(!lock.isLocked)
        #expect(make(store).contentOpened)
    }

    @Test func turningTheLockOffNeedsTheOwner() async {
        let store = SwitchableStore("on")
        let lock = make(store)
        await activate(lock)

        authenticator.result = .failed
        await lock.setEnabled(false)
        #expect(lock.isEnabled)
        #expect(store.value == "on")

        authenticator.result = .success
        await lock.setEnabled(false)
        #expect(!lock.isEnabled)
        #expect(store.value == "off")
    }

    @Test func aSettingThatCannotBeSavedDoesNotChange() async {
        let store = SwitchableStore("off")
        let lock = make(store)
        await activate(lock)
        store.saveFails = true
        await lock.setEnabled(true)
        #expect(!lock.isEnabled)
        #expect(lock.message == AppLockController.saveFailedText)
    }

    /// iOS ends the app's Face ID request without this text.
    @Test func faceIDHasItsUsageText() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String
        #expect(text?.isEmpty == false)
    }
}
