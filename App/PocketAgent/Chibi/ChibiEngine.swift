import Foundation
import chibi

// Swift side of the chibi C ABI (VendorSrc/chibi-ffi/include/chibi_c.h, ADR-058).
// Ownership: every string and sample buffer the library returns is released exactly once with its
// matching chibi_*_free, never with Swift's or C's free(). Handles are not thread-safe: each one is
// owned by a ChibiSpeaker actor, which serializes its calls and its release.

extension ChibiError {
    init(status: Int32) {
        switch status {
        case CHIBI_INVALID_INPUT: self = .invalidInput
        case CHIBI_MODEL_ERROR: self = .modelError
        case CHIBI_UNREADABLE: self = .unreadable
        case CHIBI_INFERENCE_ERR: self = .inferenceError
        case CHIBI_INTERNAL_ERR: self = .internalError
        default: self = .unknownStatus(status)
        }
    }
}

/// Releases the error string (fixed English text; the status says enough) and throws on failure.
private func checkStatus(_ status: Int32, _ error: UnsafeMutablePointer<CChar>?) throws {
    chibi_string_free(error)
    guard status == CHIBI_OK else { throw ChibiError(status: status) }
}

/// Copies an owned C string out and releases it. nil stays nil.
private func takeString(_ string: UnsafeMutablePointer<CChar>?) -> Data? {
    guard let string else { return nil }
    defer { chibi_string_free(string) }
    return Data(bytes: string, count: strlen(string))
}

/// The voice model's inventory (chibi_tts_metadata). Array order gives symbol ids and voice indexes.
struct ChibiMetadata: Decodable, Equatable, Sendable {
    let symbols: [String]
    let voices: [String]
    let pitchValues: Int
    let maxTokens: Int
    let sampleRate: Int

    enum CodingKeys: String, CodingKey {
        case symbols, voices
        case pitchValues = "pitch_values"
        case maxTokens = "max_tokens"
        case sampleRate = "sample_rate"
    }
}

/// The two voices of chibi-tts 0.2.0. Their indexes come from the model's metadata, not from this order.
enum ChibiVoice: String, CaseIterable, Identifiable, Sendable {
    case yamato
    case mio

    var id: Self { self }
}

/// One chibi-yomi handle (reader + dictionary). Not thread-safe; see ChibiSpeaker.
final class ChibiReader {
    private let handle: OpaquePointer

    /// The library copies both inputs before returning.
    init(model: Data, words: Data) throws {
        var out: OpaquePointer?
        var error: UnsafeMutablePointer<CChar>?
        let status = model.withUnsafeBytes { gguf in
            words.withUnsafeBytes { tsv in
                chibi_yomi_create(
                    gguf.baseAddress?.assumingMemoryBound(to: UInt8.self), gguf.count,
                    tsv.baseAddress?.assumingMemoryBound(to: UInt8.self), tsv.count,
                    &out, &error)
            }
        }
        try checkStatus(status, error)
        guard let out else { throw ChibiError.internalError }
        handle = out
    }

    deinit {
        chibi_yomi_free(handle)
    }

    /// Layer 1 of one sentence, which must already be NFKC-normalized and trimmed
    /// (ChibiFrontend.prepared). nil when chibi-yomi cannot read it (CHIBI_UNREADABLE).
    func readLayer1(_ sentence: String) throws -> ChibiLayer1? {
        let bytes = Array(sentence.utf8)
        var json: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        let status = bytes.withUnsafeBufferPointer {
            chibi_yomi_read_layer1(handle, $0.baseAddress, $0.count, &json, &error)
        }
        let data = takeString(json)
        if status == CHIBI_UNREADABLE {
            chibi_string_free(error)
            return nil
        }
        try checkStatus(status, error)
        guard let data, let layer = try? JSONDecoder().decode(ChibiLayer1.self, from: data)
        else { throw ChibiError.malformedLayer1 }
        return layer
    }
}

/// One chibi-tts handle. Not thread-safe; see ChibiSpeaker.
final class ChibiSynthesizer {
    private let handle: OpaquePointer
    let metadata: ChibiMetadata

    /// The library copies the model before returning and accepts 24 kHz models only.
    init(model: Data) throws {
        var out: OpaquePointer?
        var error: UnsafeMutablePointer<CChar>?
        let status = model.withUnsafeBytes { gguf in
            chibi_tts_create(gguf.baseAddress?.assumingMemoryBound(to: UInt8.self), gguf.count, &out, &error)
        }
        try checkStatus(status, error)
        guard let created = out else { throw ChibiError.internalError }
        // Read the metadata before the handle is stored, so a failure here releases the
        // handle once and never leaves a partly built object owning it.
        do {
            metadata = try Self.metadata(of: created)
        } catch {
            chibi_tts_free(created)
            throw error
        }
        handle = created
    }

    deinit {
        chibi_tts_free(handle)
    }

    private static func metadata(of handle: OpaquePointer) throws -> ChibiMetadata {
        var json: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        let status = chibi_tts_metadata(handle, &json, &error)
        let data = takeString(json)
        try checkStatus(status, error)
        guard let data, let metadata = try? JSONDecoder().decode(ChibiMetadata.self, from: data),
              metadata.sampleRate == ChibiSpeaker.sampleRate
        else { throw ChibiError.malformedMetadata }
        return metadata
    }

    /// 24 kHz mono samples of one utterance. Upstream defaults: no pitch shift, pitch range 1, seed 0.
    func synthesize(_ utterance: ChibiUtterance, voice: Int, speed: Float = 1, seed: UInt32 = 0) throws -> [Float] {
        guard let voiceIndex = UInt32(exactly: voice) else { throw ChibiError.unknownVoice }
        var ids: [UInt32] = []
        var stress: [UInt32] = []
        for (id, mark) in zip(utterance.ids, utterance.stress) {
            guard let id = UInt32(exactly: id), let mark = UInt32(exactly: mark) else { throw ChibiError.invalidInput }
            ids.append(id)
            stress.append(mark)
        }
        var samples: UnsafeMutablePointer<Float>?
        var count = 0
        var error: UnsafeMutablePointer<CChar>?
        let status = ids.withUnsafeBufferPointer { ids in
            stress.withUnsafeBufferPointer { stress in
                chibi_tts_synthesize(
                    handle, ids.baseAddress, ids.count, stress.baseAddress, stress.count,
                    voiceIndex, speed, 0, 1, seed, &samples, &count, &error)
            }
        }
        // Released with the same pointer and count it came with, exactly once.
        defer { chibi_samples_free(samples, count) }
        try checkStatus(status, error)
        guard let samples else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: count))
    }
}

/// chibi-yomi + chibi-tts as one speaker (js/tts.mjs Speaker). The actor serializes every call on
/// both handles; the handles are released with it.
actor ChibiSpeaker {
    static let sampleRate = 24_000

    struct Speech: Sendable {
        /// 24 kHz mono, peak-limited like tts.mjs `speak`. Empty when no sentence could be read.
        let samples: [Float]
        let utterances: Int
        /// Sentences chibi-yomi could not read (CHIBI_UNREADABLE), skipped without sound.
        let skippedSentences: Int
    }

    let metadata: ChibiMetadata
    private let reader: ChibiReader
    private let synthesizer: ChibiSynthesizer
    private let frontend: ChibiFrontend

    init(tts: Data, yomi: Data, words: Data) throws {
        let synthesizer = try ChibiSynthesizer(model: tts)
        reader = try ChibiReader(model: yomi, words: words)
        self.synthesizer = synthesizer
        metadata = synthesizer.metadata
        frontend = ChibiFrontend(symbols: synthesizer.metadata.symbols)
    }

    /// Checks the pinned files (size and SHA-256, ManifestModelVerifier) and loads them off the main actor.
    static func load(directory: URL) async throws -> ChibiSpeaker {
        try await Task.detached(priority: .userInitiated) {
            guard ManifestModelVerifier.verify(directory: directory, entries: ChibiModelPins.manifest).isEmpty
            else { throw ChibiError.modelFilesInvalid }
            func read(_ file: ChibiModelFile) throws -> Data {
                try Data(contentsOf: directory.appending(path: file.localName))
            }
            return try ChibiSpeaker(
                tts: read(ChibiModelPins.tts), yomi: read(ChibiModelPins.yomi), words: read(ChibiModelPins.words))
        }.value
    }

    func voiceIndex(_ voice: ChibiVoice) throws -> Int {
        guard let index = metadata.voices.firstIndex(of: voice.rawValue) else { throw ChibiError.unknownVoice }
        return index
    }

    /// The utterances of one sentence (see ChibiFrontend.utterances).
    func utterances(of sentence: String) throws -> [ChibiUtterance] {
        try frontend.utterances(
            of: sentence, maxTokens: metadata.maxTokens, pitchLevels: metadata.pitchValues
        ) { try reader.readLayer1($0) }
    }

    /// Text split into sentences (`sentences(finished(text))`), each read and synthesized in turn.
    func speak(_ text: String, voice: ChibiVoice, speed: Float = 1) throws -> Speech {
        let index = try voiceIndex(voice)
        var samples: [Float] = []
        var utterances = 0
        var skipped = 0
        for sentence in ChibiFrontend.sentences(ChibiFrontend.finished(text)) {
            try Task.checkCancellation()
            let parts = try self.utterances(of: sentence)
            if parts.isEmpty {
                skipped += 1
                continue
            }
            for part in parts {
                try Task.checkCancellation()
                samples += try synthesizer.synthesize(part, voice: index, speed: speed)
                utterances += 1
            }
        }
        ChibiFrontend.limitPeak(&samples)
        return Speech(samples: samples, utterances: utterances, skippedSentences: skipped)
    }
}
