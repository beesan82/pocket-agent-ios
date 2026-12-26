import Foundation
import UIKit

/// Shares the app-wide idle timer and finite background grace period across model downloads.
@MainActor
final class DownloadKeepAwake {
    static let shared = DownloadKeepAwake(
        setIdleTimerDisabled: { UIApplication.shared.isIdleTimerDisabled = $0 },
        beginBackgroundTask: { onExpiration in
            UIApplication.shared.beginBackgroundTask(withName: "Model download", expirationHandler: onExpiration)
        },
        endBackgroundTask: { UIApplication.shared.endBackgroundTask($0) })

    private let setIdleTimerDisabled: @MainActor (Bool) -> Void
    private let beginBackgroundTask: @MainActor (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    private let endBackgroundTask: @MainActor (UIBackgroundTaskIdentifier) -> Void

    private var holders = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(
        setIdleTimerDisabled: @escaping @MainActor (Bool) -> Void,
        beginBackgroundTask: @escaping @MainActor (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier,
        endBackgroundTask: @escaping @MainActor (UIBackgroundTaskIdentifier) -> Void
    ) {
        self.setIdleTimerDisabled = setIdleTimerDisabled
        self.beginBackgroundTask = beginBackgroundTask
        self.endBackgroundTask = endBackgroundTask
    }

    func acquire() {
        holders += 1
        guard holders == 1 else { return }
        setIdleTimerDisabled(true)
        backgroundTask = beginBackgroundTask { [weak self] in self?.endGracePeriod() }
    }

    func release() {
        guard holders > 0 else { return }
        holders -= 1
        guard holders == 0 else { return }
        setIdleTimerDisabled(false)
        endGracePeriod()
    }

    private func endGracePeriod() {
        let task = backgroundTask
        guard task != .invalid else { return }
        backgroundTask = .invalid
        endBackgroundTask(task)
    }
}

enum ModelDownloadInterruption {
    static let resumeText = "ダウンロードが中断しました。再開できます。"
    static let resumeWithReuseText = resumeText + "取得済みのファイルは再利用します。"

    static func isResumable(_ error: any Error, userCancelled: Bool = false) -> Bool {
        guard !userCancelled else { return false }

        var current: any Error = error
        var seen: [NSError] = []
        while true {
            if current is CancellationError { return true }
            let underlying = current as NSError
            if underlying.domain == NSURLErrorDomain {
                // Sleep or suspension can surface as cancellation or a loss of connectivity.
                // Keep this list to temporary transport errors and network availability restrictions.
                switch URLError.Code(rawValue: underlying.code) {
                case .cancelled, .networkConnectionLost, .timedOut, .notConnectedToInternet,
                     .dataNotAllowed, .internationalRoamingOff:
                    return true
                default:
                    break
                }
            }
            guard !seen.contains(where: { $0 === underlying }),
                  let next = underlying.userInfo[NSUnderlyingErrorKey] as? any Error
            else { return false }
            seen.append(underlying)
            current = next
        }
    }
}
