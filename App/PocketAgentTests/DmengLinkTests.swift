import Testing
import dmeng
@testable import PocketAgent

struct DmengLinkTests {
    @Test func defaultOptionsInitializeFileCheck() {
        var options = dm_open_opts()
        dm_default_opts(&options)
        #expect(options.file_check == 1)
    }

    @Test func defaultCSamplerUsesGreedyTemperature() {
        var sampler = dm_sampler()
        sampler.temp = 1
        dm_sampler_default(&sampler)
        #expect(sampler.temp <= 0)
    }

    @Test func argmaxReturnsIndexOfLargestValue() {
        let logits: [Float] = [-2, 3, 1]
        let index = logits.withUnsafeBufferPointer {
            dm_argmax($0.baseAddress, Int32($0.count))
        }
        #expect(index == 1)
    }

    @Test func swiftGreedySamplerIsGreedy() {
        #expect(DmengSampler.greedy.isGreedy)
    }
}
