import Foundation
import Testing
@testable import PocketAgentCore

/// Spike S2 (ADR-054): DiskSpaceRule at the 20GB scale of streaming-MoE model sets.
struct DiskSpaceRuleScaleTests {
    /// Real total size of the phone-store "phone-small" set.
    private let phoneSmallBytes: Int64 = 20_352_447_020
    /// Swiftlet 18GB-class set.
    private let swiftletBytes: Int64 = 18_000_000_000

    @Test func phoneSmallNeedsOneAndAHalfTimesItsSize() {
        #expect(DiskSpaceRule.requiredBytes(modelBytes: phoneSmallBytes) == 30_528_670_530)
    }

    @Test func phoneSmallBoundary() {
        let required: Int64 = 30_528_670_530
        #expect(DiskSpaceRule.canDownload(modelBytes: phoneSmallBytes, freeBytes: required))
        #expect(DiskSpaceRule.canDownload(modelBytes: phoneSmallBytes, freeBytes: required - 1) == false)
        // Room for the model itself is not enough.
        #expect(DiskSpaceRule.canDownload(modelBytes: phoneSmallBytes, freeBytes: phoneSmallBytes) == false)
    }

    @Test func swiftlet18GBBoundary() {
        let required: Int64 = 27_000_000_000
        #expect(DiskSpaceRule.requiredBytes(modelBytes: swiftletBytes) == required)
        #expect(DiskSpaceRule.canDownload(modelBytes: swiftletBytes, freeBytes: required))
        #expect(DiskSpaceRule.canDownload(modelBytes: swiftletBytes, freeBytes: required - 1) == false)
    }

    @Test func oddSizeRoundsHalfDown() {
        // Integer arithmetic: 1.5x of an odd size drops the half byte.
        #expect(DiskSpaceRule.requiredBytes(modelBytes: 20_352_447_021) == 30_528_670_531)
    }

    @Test(arguments: [
        Int64(Int32.max) + 1,        // just past 32 bits
        18_000_000_000,              // Swiftlet 18GB class
        20_352_447_020,              // phone-small
        1_000_000_000_000,           // 1TB, far beyond any phone
    ])
    func requiredBytesDoesNotOverflow(modelBytes: Int64) {
        let required = DiskSpaceRule.requiredBytes(modelBytes: modelBytes)
        #expect(required > modelBytes)
        #expect(required == modelBytes + modelBytes / 2)
        #expect(required - modelBytes == modelBytes / 2)
    }
}
