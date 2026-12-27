import Foundation
import Testing
import chibi
@testable import PocketAgent

/// Calls into chibi.xcframework (ADR-058), so the test bundle only links when every symbol the
/// Rust static library needs is resolved. No model is needed: these are the C ABI's own checks.
struct ChibiLinkTests {
    @Test func freeFunctionsAcceptNull() {
        chibi_string_free(nil)
        chibi_samples_free(nil, 0)
        chibi_yomi_free(nil)
        chibi_tts_free(nil)
    }

    @Test func notAModelIsAModelErrorWithAnOwnedMessage() {
        let bytes: [UInt8] = [0, 0, 0, 0]
        var handle: OpaquePointer?
        var error: UnsafeMutablePointer<CChar>?
        let status = bytes.withUnsafeBufferPointer {
            chibi_tts_create($0.baseAddress, $0.count, &handle, &error)
        }
        #expect(status == CHIBI_MODEL_ERROR)
        #expect(handle == nil)
        #expect(error != nil)
        chibi_string_free(error)
    }

    @Test func metadataWithoutAHandleIsInvalidInput() {
        var json: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        #expect(chibi_tts_metadata(nil, &json, &error) == CHIBI_INVALID_INPUT)
        #expect(json == nil)
        chibi_string_free(error)
    }

    @Test func aBadDictionaryIsAModelError() {
        let gguf: [UInt8] = [0]
        let words = Array("bad header".utf8)
        var handle: OpaquePointer?
        var error: UnsafeMutablePointer<CChar>?
        let status = gguf.withUnsafeBufferPointer { model in
            words.withUnsafeBufferPointer { tsv in
                chibi_yomi_create(model.baseAddress, model.count, tsv.baseAddress, tsv.count, &handle, &error)
            }
        }
        #expect(status == CHIBI_MODEL_ERROR)
        #expect(handle == nil)
        chibi_string_free(error)
    }

    @Test func mismatchedLengthsClearBothAudioSlots() {
        let ids: [UInt32] = [1, 2]
        let stress: [UInt32] = [0]
        var samples: UnsafeMutablePointer<Float>?
        var count = 42
        let status = ids.withUnsafeBufferPointer { ids in
            stress.withUnsafeBufferPointer { stress in
                chibi_tts_synthesize(
                    nil, ids.baseAddress, ids.count, stress.baseAddress, stress.count,
                    0, 1, 0, 1, 0, &samples, &count, nil)
            }
        }
        #expect(status == CHIBI_INVALID_INPUT)
        #expect(samples == nil)
        #expect(count == 0)
    }
}
