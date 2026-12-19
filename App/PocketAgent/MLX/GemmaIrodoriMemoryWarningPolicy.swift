struct GemmaIrodoriMemoryWarningPolicy {
    enum Action: Equatable {
        case clearCacheAndContinue
        case countOnly
        case stop
    }

    private(set) var count = 0
    private(set) var didStop = false
    private var firstWarningAt: ContinuousClock.Instant?

    mutating func record(at instant: ContinuousClock.Instant) -> Action {
        count += 1
        guard let firstWarningAt else {
            self.firstWarningAt = instant
            return .clearCacheAndContinue
        }

        // Give the cache clear five seconds to relieve pressure. A burst from
        // the same episode still counts, but does not extend the grace period.
        guard instant - firstWarningAt >= .seconds(5) else { return .countOnly }
        didStop = true
        return .stop
    }
}
