import Testing
@testable import PocketAgent

struct GemmaIrodoriValidationPolicyTests {
    @Test func chibiIsTheDefaultAndIrodoriStaysSelectable() {
        #expect(GemmaSpeechEngine.default == .chibi)
        #expect(GemmaSpeechEngine.allCases.contains(.irodori))
    }

    /// Only Irodori needs Gemma's memory back before it speaks (ADR-066).
    @Test func chibiSpeaksDuringGenerationAndIrodoriAfterIt() {
        #expect(GemmaIrodoriValidationMode.default(speech: .chibi) == .concurrent)
        #expect(GemmaIrodoriValidationMode.default(speech: .chibi).steps == [.loadGemma, .generateAndSpeak])
        #expect(GemmaIrodoriValidationMode.default(speech: .irodori) == .staged)
    }

    @Test func chibiAddsItsEstimateToGemmaWhenBothStayLoaded() {
        let gemma = MLXModelRegistry.gemma4E2B.approxBytes
        let margin: Int64 = 512 * 1_048_576
        let concurrent = GemmaIrodoriValidationMode.concurrent.requiredBytes(speech: .chibi)
        #expect(concurrent == gemma + GemmaSpeechEngine.chibiEstimateBytes + margin)
        // Far below what holding Irodori beside Gemma would take.
        #expect(concurrent < GemmaIrodoriValidationMode.concurrent.requiredBytes(speech: .irodori))

        var accepted = GemmaIrodoriMemoryPolicy()
        #expect(accepted.preflight(mode: .concurrent, speech: .chibi, availableBytes: concurrent) == .proceed)
        var rejected = GemmaIrodoriMemoryPolicy()
        #expect(rejected.preflight(mode: .concurrent, speech: .chibi, availableBytes: concurrent - 1)
            == .stop(.preflightInsufficient))
    }

    @Test func releasesGemmaBeforeStartingIrodoriInStagedMode() {
        #expect(GemmaIrodoriValidationMode.staged.steps == [.loadGemma, .generate, .releaseGemma, .speak])
        #expect(GemmaIrodoriValidationMode.concurrent.steps == [.loadGemma, .generateAndSpeak])
    }

    @Test(arguments: GemmaIrodoriValidationMode.allCases)
    func preflightAcceptsExactEstimateAndRejectsOneByteLess(mode: GemmaIrodoriValidationMode) {
        let gemma = MLXModelRegistry.gemma4E2B.approxBytes
        let irodori: Int64 = 1_567_663_063 // 1.46 GiB rounded to bytes
        let margin: Int64 = 512 * 1_048_576
        let estimate = (mode == .staged ? max(gemma, irodori) : gemma + irodori) + margin
        #expect(mode.requiredBytes(speech: .irodori) == estimate)

        var accepted = GemmaIrodoriMemoryPolicy()
        #expect(accepted.preflight(mode: mode, speech: .irodori, availableBytes: estimate) == .proceed)
        var rejected = GemmaIrodoriMemoryPolicy()
        #expect(rejected.preflight(mode: mode, speech: .irodori, availableBytes: estimate - 1)
            == .stop(.preflightInsufficient))
        #expect(rejected.minimumAvailableBytes == estimate - 1)
    }

    @Test func clearsCacheOnFirstWarningAndStopsOnSecond() {
        var policy = startedPolicy()
        let floor: Int64 = 134_217_728 // 128 MiB
        #expect(policy.observe(availableBytes: floor, warning: true) == .clearCache)
        #expect(policy.warningCount == 1)
        #expect(policy.cacheClearCount == 1)
        #expect(policy.observe(availableBytes: floor, warning: false) == .proceed)
        #expect(policy.observe(availableBytes: floor, warning: true) == .stop(.repeatedWarning))
        #expect(policy.warningCount == 2)
        #expect(policy.cacheClearCount == 1)
        #expect(policy.minimumAvailableBytes == floor)
        #expect(policy.observe(availableBytes: 0, warning: true) == .stop(.repeatedWarning))
        #expect(policy.warningCount == 2)
        #expect(policy.minimumAvailableBytes == floor)
    }

    @Test func stopsBelowFloorWithoutAWarning() {
        var policy = startedPolicy()
        let floor: Int64 = 134_217_728 // 128 MiB
        #expect(policy.observe(availableBytes: floor, warning: false) == .proceed)
        #expect(policy.observe(availableBytes: 134_217_727, warning: false) == .stop(.belowMemoryFloor))
        #expect(policy.warningCount == 0)
        #expect(policy.minimumAvailableBytes == 134_217_727)
    }

    @Test func floorTakesPriorityEvenOnFirstWarning() {
        var policy = startedPolicy()
        #expect(policy.observe(availableBytes: 0, warning: true) == .stop(.belowMemoryFloor))
        #expect(policy.warningCount == 1)
    }

    @Test func floorTakesPriorityWhenSecondWarningArrivesBelowFloor() {
        var policy = startedPolicy()
        #expect(policy.observe(availableBytes: 134_217_728, warning: true) == .clearCache)
        #expect(policy.observe(availableBytes: 134_217_727, warning: true) == .stop(.belowMemoryFloor))
        #expect(policy.warningCount == 2)
        #expect(policy.cacheClearCount == 1)
    }

    @Test func retainsFirstWarningDuringPreparation() {
        var policy = GemmaIrodoriMemoryPolicy()
        #expect(policy.observe(availableBytes: 0, warning: true) == .clearCache)
        let estimate = GemmaIrodoriValidationMode.staged.requiredBytes(speech: .irodori)
        #expect(policy.preflight(mode: .staged, speech: .irodori, availableBytes: estimate) == .proceed)
        #expect(policy.observe(availableBytes: estimate, warning: true) == .stop(.repeatedWarning))
    }

    private func startedPolicy() -> GemmaIrodoriMemoryPolicy {
        var policy = GemmaIrodoriMemoryPolicy()
        _ = policy.preflight(
            mode: .staged, speech: .irodori,
            availableBytes: GemmaIrodoriValidationMode.staged.requiredBytes(speech: .irodori))
        return policy
    }
}
