import Foundation
import Observation
import PocketAgentCore
import SwiftUI
import UIKit

/// Hides the content that is already built while the app is locked.
@MainActor
protocol AppLockCovering: AnyObject {
    /// False when nothing could be put in front of the content. Repeated calls keep the same cover.
    func show() -> Bool
    func hide()
}

/// The lock on the vault (ADR-069): feeds `AppLockMachine` with the app's lifecycle and the device's
/// owner authentication, and keeps the content covered or not built at all while it is locked.
@MainActor
@Observable
final class AppLockController {
    static let failedText = "認証できませんでした。もう一度お試しください。"
    static let unavailableText = "iPhone のパスコードが未設定のため、認証できません。「設定」アプリでパスコードを設定してから、もう一度お試しください。"
    static let saveFailedText = "ロックの設定を保存できませんでした。もう一度お試しください。"
    static let unlockReason = "会話や記録を表示します"
    static let changeReason = "ロックの設定を変更します"

    private(set) var machine: AppLockMachine
    /// The content may exist. False until the first unlock, so a locked launch builds none of it.
    private(set) var contentOpened: Bool
    private(set) var message: String?
    /// The setting is being changed: at the first launch, or in Settings.
    private(set) var isChanging = false

    var isLocked: Bool { machine.isLocked }
    var phase: AppLockMachine.Phase { machine.phase }
    var isEnabled: Bool { machine.locksOnLeaving }

    @ObservationIgnored var cover: (any AppLockCovering)?
    @ObservationIgnored private(set) var promptTask: Task<Void, Never>?
    /// In the Keychain, not UserDefaults: before the phone's first unlock UserDefaults reads as "never
    /// set", which would offer the first choice (and so a way in) to whoever holds the phone.
    @ObservationIgnored private let store: any CredentialStore
    @ObservationIgnored private let authenticator: any OwnerAuthenticating
    @ObservationIgnored private var isActive = false

    private static let onValue = "on"
    private static let offValue = "off"

    init(
        store: any CredentialStore = KeychainCredentialStore(
            service: "com.beesan82.pocketagent.applock", account: "setting"),
        authenticator: any OwnerAuthenticating = DeviceOwnerAuthenticator(),
        notificationCenter: NotificationCenter = .default
    ) {
        self.store = store
        self.authenticator = authenticator
        let machine = AppLockMachine(setting: Self.readSetting(store))
        self.machine = machine
        contentOpened = !machine.isLocked
        // UIKit's notifications, not `scenePhase`: the cover must be up before this one returns,
        // because the app switcher's picture is taken right after it. Posted on the main thread.
        // Lives as long as the app, so the observers are never removed.
        _ = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground() }
        }
        _ = notificationCenter.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didBecomeActive() }
        }
    }

    // MARK: Unlocking

    func unlock() async {
        guard machine.beginAuthentication() else { return }
        message = nil
        let result = await authenticator.authenticate(reason: Self.unlockReason)
        machine.finishAuthentication(succeeded: result == .success)
        applyLock()
        guard isLocked else { return }
        if machine.shouldPrompt {
            // Interrupted by leaving the app. If it is already back, nothing else would ask again.
            promptIfDue()
        } else {
            message = Self.text(for: result)
        }
    }

    // MARK: The setting

    /// The answer to the first launch's question. Turning it on checks at once that it can be opened again.
    func answerFirstChoice(lockOn: Bool) async {
        guard phase == .choosing else { return }
        await change(lockOn: lockOn, needsAuthentication: lockOn)
    }

    /// Settings. Turning the lock off asks too, or an unlocked phone would be enough to remove it.
    func setEnabled(_ enabled: Bool) async {
        guard phase == .open, enabled != isEnabled else { return }
        await change(lockOn: enabled, needsAuthentication: true)
    }

    private func change(lockOn: Bool, needsAuthentication: Bool) async {
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        message = nil
        if needsAuthentication {
            let before = phase
            let result = await authenticator.authenticate(reason: Self.changeReason)
            // Leaving the app meanwhile cancels the change.
            guard isActive, phase == before else { return }
            guard result == .success else {
                message = Self.text(for: result)
                return
            }
        }
        do {
            try store.saveAPIKey(lockOn ? Self.onValue : Self.offValue)
        } catch {
            message = Self.saveFailedText
            return
        }
        machine.choose(lockOn: lockOn)
        applyLock()
    }

    // MARK: Lifecycle

    private func didEnterBackground() {
        isActive = false
        message = nil
        machine.didEnterBackground()
        applyLock()
        authenticator.cancel()
    }

    private func didBecomeActive() {
        isActive = true
        if machine.setting == .unreadable {
            machine.reread(Self.readSetting(store))
        }
        applyLock()
        promptIfDue()
    }

    private func promptIfDue() {
        guard isActive, machine.shouldPrompt else { return }
        promptTask = Task { await unlock() }
    }

    private func applyLock() {
        if !isLocked {
            contentOpened = true
            cover?.hide()
        } else if contentOpened, cover?.show() != true {
            contentOpened = false  // no cover: rather drop the screens than show them
        }
    }

    private static func text(for result: OwnerAuthResult) -> String? {
        switch result {
        case .success: nil
        case .failed: failedText
        case .unavailable: unavailableText
        }
    }

    private static func readSetting(_ store: any CredentialStore) -> AppLockMachine.Setting {
        do {
            switch try store.readAPIKey() {
            case nil: return .undecided
            case offValue: return .off
            default: return .on
            }
        } catch {
            return .unreadable
        }
    }
}

extension View {
    /// Ends what this screen runs when the app locks: recording, generation, reading aloud.
    func onAppLock(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(OnAppLock(action: action))
    }
}

private struct OnAppLock: ViewModifier {
    let action: @MainActor () -> Void
    @Environment(AppLockController.self) private var lock

    func body(content: Content) -> some View {
        content.onChange(of: lock.isLocked) { _, locked in
            if locked { action() }
        }
    }
}
