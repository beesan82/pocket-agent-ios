import Foundation
import LocalAuthentication

enum OwnerAuthResult: Sendable, Equatable {
    case success
    case failed
    /// The phone has no passcode, so there is nothing to check against. Never treated as a success.
    case unavailable
}

/// Asks the phone's owner to prove it is them.
@MainActor
protocol OwnerAuthenticating: AnyObject {
    func authenticate(reason: String) async -> OwnerAuthResult
    /// Ends a running `authenticate`, which then returns `.failed`.
    func cancel()
}

/// Face ID / Touch ID, falling back to the phone's passcode (`.deviceOwnerAuthentication`).
@MainActor
final class DeviceOwnerAuthenticator: OwnerAuthenticating {
    private var context: LAContext?

    func authenticate(reason: String) async -> OwnerAuthResult {
        cancel()
        // A new context every time: a used one would answer from its earlier success.
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return .unavailable }
        self.context = context
        let succeeded = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            // Called on a private queue; @Sendable keeps the closure off the main actor.
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { @Sendable success, _ in
                continuation.resume(returning: success)
            }
        }
        if self.context === context { self.context = nil }
        return succeeded ? .success : .failed
    }

    func cancel() {
        context?.invalidate()
        context = nil
    }
}
