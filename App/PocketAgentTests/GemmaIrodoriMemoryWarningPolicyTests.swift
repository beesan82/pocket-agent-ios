import Testing
@testable import PocketAgent

struct GemmaIrodoriMemoryWarningPolicyTests {
    @Test func firstWarningClearsCacheAndContinues() {
        var policy = GemmaIrodoriMemoryWarningPolicy()
        let action = policy.record(at: ContinuousClock.now)

        #expect(action == .clearCacheAndContinue)
        #expect(policy.count == 1)
    }

    @Test func warningsWithinGracePeriodCountWithoutStopping() {
        var policy = GemmaIrodoriMemoryWarningPolicy()
        let first = ContinuousClock.now
        _ = policy.record(at: first)

        let second = policy.record(at: first + .seconds(1))
        let third = policy.record(at: first + .milliseconds(4_999))

        #expect(second == .countOnly)
        #expect(third == .countOnly)
        #expect(policy.count == 3)
    }

    @Test func gracePeriodEndsFiveSecondsAfterFirstWarning() {
        var policy = GemmaIrodoriMemoryWarningPolicy()
        let first = ContinuousClock.now
        _ = policy.record(at: first)
        _ = policy.record(at: first + .seconds(4))

        let action = policy.record(at: first + .seconds(5))

        #expect(action == .stop)
        #expect(policy.count == 3)
    }

    @Test func freshPolicyTreatsNextWarningAsFirst() {
        var policy = GemmaIrodoriMemoryWarningPolicy()
        let first = ContinuousClock.now
        _ = policy.record(at: first)
        _ = policy.record(at: first + .seconds(6))

        policy = GemmaIrodoriMemoryWarningPolicy()
        let action = policy.record(at: first + .seconds(7))

        #expect(action == .clearCacheAndContinue)
        #expect(policy.count == 1)
    }
}
