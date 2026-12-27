import Foundation
import Testing
import UIKit
@testable import PocketAgent

struct ModelDownloadInterruptionTests {
    @Test(arguments: [
        URLError.Code.cancelled, .networkConnectionLost, .timedOut, .notConnectedToInternet,
        .dataNotAllowed, .internationalRoamingOff,
    ])
    func resumableURLFailures(code: URLError.Code) {
        #expect(ModelDownloadInterruption.isResumable(URLError(code)))
    }

    @Test func unwrapsUnderlyingErrors() {
        let sdkError = NSError(domain: "SDK", code: 1, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "Hub", code: 2, userInfo: [
                NSUnderlyingErrorKey: URLError(.networkConnectionLost),
            ]),
        ])
        #expect(ModelDownloadInterruption.isResumable(sdkError))
    }

    @Test func distinguishesCancellationFromUserCancel() {
        #expect(ModelDownloadInterruption.isResumable(CancellationError()))
        #expect(!ModelDownloadInterruption.isResumable(CancellationError(), userCancelled: true))
        #expect(!ModelDownloadInterruption.isResumable(URLError(.cancelled), userCancelled: true))
    }

    @Test func rejectsOtherErrors() {
        #expect(!ModelDownloadInterruption.isResumable(URLError(.badServerResponse)))
        #expect(!ModelDownloadInterruption.isResumable(NSError(domain: "SDK", code: -1005)))
    }
}

@MainActor
final class DownloadKeepAwakeProbe {
    private(set) var idleTimerChanges: [Bool] = []
    private(set) var starts = 0
    private(set) var ended: [UIBackgroundTaskIdentifier] = []
    private var expire: (@MainActor @Sendable () -> Void)?
    private let identifier = UIBackgroundTaskIdentifier(rawValue: 1)

    lazy var helper = DownloadKeepAwake(
        setIdleTimerDisabled: { [unowned self] disabled in idleTimerChanges.append(disabled) },
        beginBackgroundTask: { [unowned self] onExpiration in
            starts += 1
            expire = onExpiration
            return identifier
        },
        endBackgroundTask: { [unowned self] task in ended.append(task) })

    func expireBackgroundTask() {
        expire?()
    }
}

@MainActor
struct DownloadKeepAwakeTests {
    @Test func holdsEffectsUntilLastRelease() {
        let probe = DownloadKeepAwakeProbe()
        probe.helper.release()
        probe.helper.acquire()
        probe.helper.acquire()
        #expect(probe.idleTimerChanges == [true])
        #expect(probe.starts == 1)

        probe.helper.release()
        #expect(probe.idleTimerChanges == [true])
        #expect(probe.ended.isEmpty)

        probe.helper.release()
        probe.helper.release()
        #expect(probe.idleTimerChanges == [true, false])
        #expect(probe.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test func expirationEndsGracePeriodEvenIfDownloadIsStillActive() {
        let probe = DownloadKeepAwakeProbe()
        probe.helper.acquire()
        probe.expireBackgroundTask()
        #expect(probe.ended.count == 1)
        #expect(probe.idleTimerChanges == [true])

        probe.helper.release()
        #expect(probe.ended.count == 1)
        #expect(probe.idleTimerChanges == [true, false])
    }
}
