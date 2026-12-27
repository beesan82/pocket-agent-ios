/// When the app's content may be on screen (ADR-069). Pure state: the app feeds it the setting,
/// the lifecycle and the results of the device's owner authentication.
///
/// Anything unclear stays locked: a setting that cannot be read counts as on, and an
/// authentication that was interrupted by leaving the app never opens it.
public struct AppLockMachine: Sendable, Equatable {
    public enum Setting: Sendable, Equatable {
        /// Never asked on this phone: the user chooses before any content is shown.
        case undecided
        case on, off
        /// The stored value could not be read (e.g. launched before the phone was unlocked).
        case unreadable
    }

    public enum Phase: Sendable, Equatable {
        case choosing, locked, authenticating, open
    }

    public private(set) var setting: Setting
    public private(set) var phase: Phase
    /// The next time the app is in front, ask without a tap. Once per launch and per return only:
    /// closing the system prompt makes the app active again, which must not reopen it forever.
    private var promptIsDue = true
    private var interrupted = false

    public init(setting: Setting) {
        self.setting = setting
        phase = Self.initialPhase(for: setting)
    }

    /// No content on screen, and nothing that belongs to it runs.
    public var isLocked: Bool { phase != .open }
    /// Leaving the app locks it.
    public var locksOnLeaving: Bool { setting == .on || setting == .unreadable }
    public var shouldPrompt: Bool { phase == .locked && promptIsDue }

    /// The app went to the background (also when the phone itself was locked).
    public mutating func didEnterBackground() {
        promptIsDue = true
        switch phase {
        case .open:
            if locksOnLeaving { phase = .locked }
        case .authenticating:
            interrupted = true
        case .choosing, .locked:
            break
        }
    }

    /// False when there is nothing to unlock or an authentication already runs.
    public mutating func beginAuthentication() -> Bool {
        guard phase == .locked else { return false }
        phase = .authenticating
        promptIsDue = false
        interrupted = false
        return true
    }

    public mutating func finishAuthentication(succeeded: Bool) {
        guard phase == .authenticating else { return }
        phase = succeeded && !interrupted ? .open : .locked
        interrupted = false
    }

    /// The first choice, or a later change in Settings. Ignored while locked.
    public mutating func choose(lockOn: Bool) {
        guard phase == .choosing || phase == .open else { return }
        setting = lockOn ? .on : .off
        phase = .open
    }

    /// Another try at a setting that could not be read before.
    public mutating func reread(_ value: Setting) {
        guard setting == .unreadable, phase == .locked else { return }
        setting = value
        phase = Self.initialPhase(for: value)
    }

    private static func initialPhase(for setting: Setting) -> Phase {
        switch setting {
        case .undecided: .choosing
        case .on, .unreadable: .locked
        case .off: .open
        }
    }
}
