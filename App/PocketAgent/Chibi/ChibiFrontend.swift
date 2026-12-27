import Foundation

/// Errors of the chibi-tts path (ADR-058). Case names only: none carries text, so they are
/// safe for `GemmaIrodoriErrorSummary` and the measurement log (ADR-026, ADR-061).
enum ChibiError: Error, Equatable, Sendable {
    // Statuses of the C ABI (chibi_c.h).
    case invalidInput
    case modelError
    case unreadable
    case inferenceError
    case internalError
    case unknownStatus(Int32)
    // Swift side.
    case malformedLayer1
    case malformedMetadata
    case unknownVoice
    case unknownSymbol
    case modelFilesInvalid
}

/// Layer 1 of layout ja-l1-1 as chibi-yomi gives it: symbols with pitch 0...3, `<bos>` to `<eos>`.
/// The reading (`tokens`) in the same JSON is never decoded, so it is never held in Swift.
struct ChibiLayer1: Decodable, Equatable, Sendable {
    let symbols: [String]
    let pitch: [Int]
}

/// What the model reads of a layer 1 (frontend.js `result`).
struct ChibiModelInput: Equatable, Sendable {
    let symbols: [String]
    let ids: [Int]
    let stress: [Int]
    let unknown: [String]
}

/// One utterance the synthesizer takes in a single call.
struct ChibiUtterance: Equatable, Sendable {
    let ids: [Int]
    let stress: [Int]
    /// Phonemes with pitch marks ("<bos> hL aL shF …"). Derived from the spoken text,
    /// so it must never reach the measurement log (ADR-026).
    let text: String
}

/// Swift port of chibi-runtime js/frontend.js (pinned commit 2f92f5b, ADR-058): layer 1 → model input
/// (`reader(symbols).fromLayer1`, rule devoice-v2), `sentences`, `finished`, `shorter`, and the
/// utterance split of js/tts.mjs `Speaker.utterances` (maxTokens - 12). Keep it line for line with
/// upstream; the vectors in ChibiFrontendTests come from upstream test/layer1.json.
///
/// JS iterates strings by code point (`[...text]`), so the text functions work on Unicode scalars.
struct ChibiFrontend: Sendable {
    static let pad = "<pad>", bos = "<bos>", eos = "<eos>", sp = "<sp>", unk = "<unk>"
    static let punctuation = ["_", "?", "!"]
    /// The model's input limit minus this margin decides when a sentence is split again (tts.mjs).
    static let tokenMargin = 12

    // Layer 1 pitch: 1 low, 2 high, 3 high with a fall after it.
    private static let high = 2, fall = 3
    private static let moraEnd: Set<String> = ["a", "i", "u", "e", "o", "A", "I", "U", "E", "O", "N", "cl"]
    private static let voicelessOnsets: Set<String> = [
        "k", "s", "t", "h", "p", "f", "sh", "ch", "ts", "ky", "hy", "py", "fy", "ty", "kw",
    ]
    private static let fricatives: Set<String> = ["s", "sh", "h", "f", "hy", "fy"]
    private static let finalMarks: Set<String> = ["_", "?", "!", "<eos>"]
    private static let pitchMarks = ["", "L", "H", "F"]

    private let id: [String: Int]
    private let phones: Set<String>

    /// `symbols`: the model's inventory in id order (metadata `symbols`).
    init(symbols: [String]) {
        var id: [String: Int] = [:]
        // Like JS `new Map(...)`: a repeated name keeps its last index.
        for (index, symbol) in symbols.enumerated() { id[symbol] = index }
        self.id = id
        let specials = Set([Self.pad, Self.bos, Self.eos, Self.sp, Self.unk] + Self.punctuation)
        phones = Set(symbols.filter { !specials.contains($0) })
    }

    // MARK: Layer 1 → model input

    /// `read.fromLayer1`: names the model does not have become `<unk>`; nil when nothing is pronounced.
    func fromLayer1(_ layer: [String], pitch: [Int], pitchLevels: Int) throws -> ChibiModelInput? {
        guard layer.count == pitch.count else { throw ChibiError.malformedLayer1 }
        var unknown: [String] = []
        var named: [String] = []
        for symbol in layer {
            if id[symbol] != nil {
                named.append(symbol)
            } else {
                unknown.append(symbol)
                named.append(Self.unk)
            }
        }
        guard named.contains(where: { phones.contains($0) || $0 == Self.unk }) else { return nil }
        return try modelInput(named, pitch: pitch, pitchLevels: pitchLevels, unknown: unknown)
    }

    /// `modelInput`: devoiced by rule; a fall is read as high by a model with three pitch values.
    private func modelInput(
        _ layer: [String], pitch: [Int], pitchLevels: Int, unknown: [String]
    ) throws -> ChibiModelInput {
        let stress = pitchLevels == 4 ? pitch : pitch.map { $0 == Self.fall ? Self.high : $0 }
        let symbols = devoice(layer, stress: pitch)
        var ids: [Int] = []
        ids.reserveCapacity(symbols.count)
        for symbol in symbols {
            guard let index = id[symbol] else { throw ChibiError.unknownSymbol }
            ids.append(index)
        }
        return ChibiModelInput(symbols: symbols, ids: ids, stress: stress, unknown: unknown)
    }

    private struct Mora {
        let onset: [String]
        let end: Int
        let pitch: Int
        var after: String
    }

    /// Rule devoice-v2 (chibi_tts.text.devoice).
    func devoice(_ symbols: [String], stress: [Int]) -> [String] {
        var morae: [Mora] = []
        var onset: [String] = []
        for (index, symbol) in symbols.enumerated() {
            if symbol == Self.sp || symbol == Self.eos || Self.punctuation.contains(symbol) {
                if let last = morae.indices.last, morae[last].after.isEmpty || morae[last].after == Self.sp {
                    morae[last].after = symbol
                }
                continue
            }
            if Self.moraEnd.contains(symbol) {
                morae.append(Mora(onset: onset, end: index, pitch: stress[index], after: ""))
                onset = []
            } else if phones.contains(symbol) {
                onset.append(symbol)
            }
        }

        // `out` only changes after the loop, so the checks read `symbols` as upstream reads `out`.
        func candidate(_ mora: Mora) -> Bool {
            (symbols[mora.end] == "i" || symbols[mora.end] == "u")
                && (mora.onset.last.map { Self.voicelessOnsets.contains($0) } ?? false)
        }
        func canGo(_ k: Int) -> Bool {
            let mora = morae[k]
            if Self.finalMarks.contains(mora.after) || k + 1 == morae.count {
                return mora.onset.last == "s" && symbols[mora.end] == "u"
            }
            let next = morae[k + 1]
            return mora.pitch != Self.fall && symbols[next.end] != "cl"
                && (next.onset.first.map { Self.voicelessOnsets.contains($0) } ?? false)
        }

        var done = Array(repeating: false, count: morae.count)
        var k = 0
        while k < morae.count {
            if !candidate(morae[k]) || (k > 0 && done[k - 1]) || !canGo(k) {
                k += 1
                continue
            }
            if k + 1 < morae.count, !Self.finalMarks.contains(morae[k].after),
               let first = morae[k + 1].onset.first, Self.fricatives.contains(first),
               candidate(morae[k + 1]), canGo(k + 1) {
                done[k + 1] = true
                k += 2
                continue
            }
            done[k] = true
            k += 1
        }
        var out = symbols
        for (index, mora) in morae.enumerated() where done[index] {
            out[mora.end] = out[mora.end].uppercased()
        }
        return out
    }

    // MARK: Utterances (tts.mjs Speaker.utterances)

    /// A sentence's utterances: one, or more where it has more phonemes than `maxTokens - 12`.
    /// `read` gets the NFKC-normalized, trimmed sentence (the C ABI's calling condition) and returns
    /// nil when chibi-yomi cannot read it; such a sentence gives no utterance and is skipped.
    func utterances(
        of sentence: String, maxTokens: Int, pitchLevels: Int, read: (String) throws -> ChibiLayer1?
    ) throws -> [ChibiUtterance] {
        guard let layer = try read(Self.prepared(sentence)), !layer.symbols.isEmpty,
              let result = try fromLayer1(Self.checked(layer).symbols, pitch: layer.pitch, pitchLevels: pitchLevels)
        else { return [] }
        if result.ids.count <= maxTokens - Self.tokenMargin {
            let text = zip(result.symbols, result.stress).map { $0 + Self.pitchMarks[$1] }.joined(separator: " ")
            return [ChibiUtterance(ids: result.ids, stress: result.stress, text: text)]
        }
        return try Self.shorter(sentence).flatMap {
            try utterances(of: $0, maxTokens: maxTokens, pitchLevels: pitchLevels, read: read)
        }
    }

    /// `sentence.normalize("NFKC").trim()`. Foundation's compatibility mapping can leave half-width
    /// kana with a voiced mark decomposed (ｶﾞ → カ + U+3099), so the canonical composition follows it.
    static func prepared(_ sentence: String) -> String {
        let normalized = sentence.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
        return string(trimmed(Array(normalized.unicodeScalars)))
    }

    /// tts.mjs `checked`: a layer 1 not of the layout would be spoken as other sounds than the text's.
    static func checked(_ layer: ChibiLayer1) throws -> ChibiLayer1 {
        guard layer.symbols.count == layer.pitch.count,
              layer.symbols.first == bos, layer.symbols.last == eos,
              layer.pitch.allSatisfy({ (0..<pitchMarks.count).contains($0) })
        else { throw ChibiError.malformedLayer1 }
        return layer
    }

    /// tts.mjs `limitPeak`: scales the whole clip down where it peaks above `peak`.
    static func limitPeak(_ audio: inout [Float], peak: Float = 0.99) {
        let loudest = audio.reduce(Float(0)) { max($0, abs($1)) }
        guard loudest > peak else { return }
        let scale = peak / loudest
        for index in audio.indices { audio[index] *= scale }
    }

    // MARK: Text (frontend.js sentences, finished, shorter)

    private static let ends = Set("。．！？!?…".unicodeScalars)
    private static let opening = Set("「『（(【〈《“‘".unicodeScalars)
    private static let closing = Set("」』）)】〉》\"'”’".unicodeScalars)
    private static let pauses = Set("、，,".unicodeScalars)
    private static let pieceEnds = Set("、，,；;：:".unicodeScalars)

    /// Sentences end after 。！？ (or ． ! ? …) outside brackets, together with the closing brackets and
    /// marks right after them; line breaks end one too. A ． between two digits is a decimal point.
    static func sentences(_ text: String) -> [String] {
        var parts: [[Unicode.Scalar]] = []
        let lines = text.unicodeScalars.split(omittingEmptySubsequences: true) { $0 == "\r" || $0 == "\n" }
        for line in lines {
            let chars = trimmed(collapsingSpaces(Array(line)))
            var current: [Unicode.Scalar] = []
            var depth = 0
            var ended = false
            for (index, char) in chars.enumerated() {
                if ended && (closing.contains(char) || ends.contains(char)) {
                    parts[parts.count - 1].append(char)     // 行こう！」 keeps its bracket, ！？ stays together
                    continue
                }
                ended = false
                current.append(char)
                if opening.contains(char) {
                    depth += 1
                } else if closing.contains(char) && depth > 0 {
                    depth -= 1
                } else if ends.contains(char) && depth == 0 && !isDecimalPoint(chars, index) {
                    parts.append(current)
                    current = []
                    ended = true
                }
            }
            if !trimmed(current).isEmpty { parts.append(current) }
        }
        var merged: [[Unicode.Scalar]] = []
        for part in parts {
            if !merged.isEmpty && !part.contains(where: isLetterOrNumber) {
                merged[merged.count - 1] += part
            } else {
                merged.append(part)
            }
        }
        return merged.filter { $0.contains(where: isLetterOrNumber) }.map { string(trimmed($0)) }
    }

    /// 。 is added when the text ends without a final mark.
    static func finished(_ text: String) -> String {
        var body = Array(text.unicodeScalars)
        while let last = body.last, isSpace(last) { body.removeLast() }
        guard !body.isEmpty else { return text }
        var end = body.count
        while end > 0 && closing.contains(body[end - 1]) { end -= 1 }
        if end > 0 && (ends.contains(body[end - 1]) || pauses.contains(body[end - 1])) { return text }
        return string(body) + "。"
    }

    /// Smaller pieces: after 、 and the like, else two halves by characters.
    static func shorter(_ text: String) -> [String] {
        var pieces: [String] = []
        var current: [Unicode.Scalar] = []
        for char in text.unicodeScalars {
            current.append(char)
            if pieceEnds.contains(char) {
                pieces.append(string(current))
                current = []
            }
        }
        if !current.isEmpty { pieces.append(string(current)) }
        if pieces.count > 1 { return pieces }
        let chars = Array(text.unicodeScalars)
        guard chars.count >= 2 else { return [] }
        let half = (chars.count + 1) / 2
        return [string(chars[..<half]), string(chars[half...])]
    }

    // JS `\s` (and what String.prototype.trim removes), plus U+FEFF which frontend.js adds.
    private static func isSpace(_ char: Unicode.Scalar) -> Bool {
        switch char.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            true
        default:
            false
        }
    }

    // `/[\p{L}\p{N}]/u`.
    private static func isLetterOrNumber(_ char: Unicode.Scalar) -> Bool {
        switch char.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    private static func isDecimalPoint(_ chars: [Unicode.Scalar], _ index: Int) -> Bool {
        chars[index] == "．" && index > 0 && index < chars.count - 1
            && chars[index - 1].properties.generalCategory == .decimalNumber
            && chars[index + 1].properties.generalCategory == .decimalNumber
    }

    private static func collapsingSpaces(_ chars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        var inSpace = false
        for char in chars {
            if isSpace(char) {
                if !inSpace { out.append(" ") }
                inSpace = true
            } else {
                out.append(char)
                inSpace = false
            }
        }
        return out
    }

    private static func trimmed(_ chars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        guard let first = chars.firstIndex(where: { !isSpace($0) }),
              let last = chars.lastIndex(where: { !isSpace($0) })
        else { return [] }
        return Array(chars[first...last])
    }

    private static func string(_ chars: some Sequence<Unicode.Scalar>) -> String {
        String(String.UnicodeScalarView(chars))
    }
}
