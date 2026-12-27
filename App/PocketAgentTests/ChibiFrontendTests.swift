import Foundation
import Testing
@testable import PocketAgent

/// The Swift port of chibi-runtime js/frontend.js (ADR-058) against upstream's vectors.
///
/// Layer 1 inputs are upstream test/layer1.json (ChibiUpstreamVectors). The devoiced positions were
/// worked out by applying frontend.js rule devoice-v2 by hand; the text cases follow frontend.js
/// `sentences` / `finished` / `shorter` and tts.mjs `Speaker.utterances`.
struct ChibiFrontendTests {
    // chibi-tts's symbols in id order, as upstream test/layer1.test.mjs gives them.
    static let symbols = [
        "<pad>", "<bos>", "<eos>", "<sp>", "<unk>", "_", "?", "!", "a", "i", "u", "e", "o", "A", "I", "U", "E", "O",
        "k", "g", "s", "z", "t", "d", "n", "h", "b", "p", "m", "y", "r", "w", "f", "j", "v", "N", "cl", "sh", "ch", "ts",
        "ky", "gy", "hy", "by", "py", "my", "ny", "ry", "fy", "ty", "dy", "kw", "gw",
    ]

    private struct Record: Decodable {
        let text: String
        let symbols: [String]
        let pitch: [Int]
    }

    private static func records() throws -> [Record] {
        try JSONDecoder().decode([Record].self, from: Data(ChibiUpstreamVectors.layer1JSON.utf8))
    }

    /// Indexes of the vowels devoiced by rule devoice-v2, per record of layer1.json, in file order.
    private static let devoiced: [[Int]] = [
        [], [], [3, 29], [19], [32], [], [], [5], [], [],
        [], [26], [29], [], [], [], [], [], [], [],
        [10, 29], [], [], [10], [], [], [], [], [25], [17],
    ]

    private let frontend = ChibiFrontend(symbols: ChibiFrontendTests.symbols)

    private func ids(_ symbols: [String]) -> [Int] {
        symbols.map { Self.symbols.firstIndex(of: $0) ?? -1 }
    }

    @Test func upstreamLayer1VectorsGiveTheModelInputOfFourPitchValues() throws {
        let records = try Self.records()
        try #require(records.count == Self.devoiced.count)
        for (record, devoiced) in zip(records, Self.devoiced) {
            var expected = record.symbols
            for index in devoiced { expected[index] = expected[index].uppercased() }
            let input = try #require(try frontend.fromLayer1(record.symbols, pitch: record.pitch, pitchLevels: 4))
            #expect(input.symbols == expected, "\(record.text)")
            #expect(input.stress == record.pitch, "\(record.text)")
            #expect(input.ids == ids(expected), "\(record.text)")
            #expect(input.unknown.isEmpty)
        }
    }

    @Test func aModelWithThreePitchValuesReadsAFallAsHigh() throws {
        for record in try Self.records() {
            let input = try #require(try frontend.fromLayer1(record.symbols, pitch: record.pitch, pitchLevels: 3))
            #expect(input.stress == record.pitch.map { $0 == 3 ? 2 : $0 }, "\(record.text)")
        }
    }

    @Test func devoicesTheSecondOfTwoMoraeBeforeAFricative() throws {
        // き す し た: す devoices before し, so し does not (ku, su, shi, ta).
        let layer = ["<bos>", "k", "i", "s", "u", "sh", "i", "t", "a", "_", "<eos>"]
        let input = try #require(try frontend.fromLayer1(layer, pitch: [0, 1, 1, 2, 2, 2, 2, 2, 2, 0, 0], pitchLevels: 4))
        #expect(input.symbols == ["<bos>", "k", "i", "s", "U", "sh", "i", "t", "a", "_", "<eos>"])
    }

    @Test func devoicesFinalSuAndNotAfterADevoicedMora() throws {
        let layer = ["<bos>", "h", "i", "s", "u", "<sp>", "k", "u", "s", "u", "?", "<eos>"]
        let pitch = [0, 3, 3, 1, 1, 0, 1, 1, 2, 2, 0, 0]
        let input = try #require(try frontend.fromLayer1(layer, pitch: pitch, pitchLevels: 3))
        #expect(input.symbols == ["<bos>", "h", "i", "s", "U", "<sp>", "k", "u", "s", "U", "?", "<eos>"])
        #expect(input.stress == [0, 2, 2, 1, 1, 0, 1, 1, 2, 2, 0, 0])

        let lone = try #require(try frontend.fromLayer1(["<bos>", "s", "u", "<eos>"], pitch: [0, 1, 1, 0], pitchLevels: 4))
        #expect(lone.symbols == ["<bos>", "s", "U", "<eos>"])

        let geminate = ["<bos>", "ts", "u", "k", "u", "cl", "t", "a", "!", "<eos>"]
        let beforeGeminate = try #require(
            try frontend.fromLayer1(geminate, pitch: [0, 1, 1, 2, 2, 2, 2, 2, 0, 0], pitchLevels: 4))
        #expect(beforeGeminate.symbols == ["<bos>", "ts", "U", "k", "u", "cl", "t", "a", "!", "<eos>"])
    }

    @Test func unknownNamesBecomeUnkAndNothingToPronounceIsNil() throws {
        let input = try #require(try frontend.fromLayer1(["<bos>", "x", "a", "_", "<eos>"], pitch: [0, 1, 1, 0, 0], pitchLevels: 4))
        #expect(input.symbols == ["<bos>", "<unk>", "a", "_", "<eos>"])
        #expect(input.ids == [1, 4, 8, 5, 2])
        #expect(input.unknown == ["x"])
        #expect(try frontend.fromLayer1(["<bos>", "_", "<eos>"], pitch: [0, 0, 0], pitchLevels: 4) == nil)
        #expect(throws: ChibiError.malformedLayer1) {
            try frontend.fromLayer1(["<bos>", "a", "<eos>"], pitch: [0, 1], pitchLevels: 4)
        }
    }

    /// tts.mjs test "a Speaker speaks the reading of a reader that is not chibi-yomi" (ハシ'ヲ/ワタル).
    @Test func speaksUpstreamsHashiWoWataruUtterance() throws {
        let layer = ChibiLayer1(
            symbols: ["<bos>", "h", "a", "sh", "i", "o", "<sp>", "w", "a", "t", "a", "r", "u", "_", "<eos>"],
            pitch: [0, 1, 1, 3, 3, 1, 0, 1, 1, 2, 2, 2, 2, 0, 0])
        var read: [String] = []
        let utterances = try frontend.utterances(of: "橋を渡る。", maxTokens: 256, pitchLevels: 4) {
            read.append($0)
            return layer
        }
        #expect(read == ["橋を渡る。"])
        let utterance = try #require(utterances.first)
        #expect(utterances.count == 1)
        #expect(utterance.text == "<bos> hL aL shF iF oL <sp> wL aL tH aH rH uH _ <eos>")
        #expect(utterance.ids == utterance.text.split(separator: " ").map { mark in
            let name = mark.last.map { "LHF".contains($0) } == true ? String(mark.dropLast()) : String(mark)
            return Self.symbols.firstIndex(of: name) ?? -1
        })
    }

    @Test func refusesALayerThatIsNotOfTheLayout() {
        let good = ChibiLayer1(symbols: ["<bos>", "a", "<eos>"], pitch: [0, 1, 0])
        #expect(throws: ChibiError.malformedLayer1) {
            try ChibiFrontend.checked(ChibiLayer1(symbols: good.symbols, pitch: [1, 0]))
        }
        #expect(throws: ChibiError.malformedLayer1) {
            try ChibiFrontend.checked(ChibiLayer1(symbols: ["a", "<eos>"], pitch: [1, 0]))
        }
        #expect(throws: ChibiError.malformedLayer1) {
            try ChibiFrontend.checked(ChibiLayer1(symbols: good.symbols, pitch: [0, 4, 0]))
        }
        #expect((try? ChibiFrontend.checked(good)) == good)
    }

    // MARK: Utterances and the maxTokens - 12 split

    /// Stand-in reader: each code point is a vowel, 、 a pause; a sentence with × cannot be read.
    private static func fakeRead(_ sentence: String) -> ChibiLayer1? {
        if sentence.contains("×") { return nil }
        var symbols = ["<bos>"]
        var pitch = [0]
        for char in sentence.unicodeScalars {
            symbols.append(char == "、" ? "_" : "a")
            pitch.append(char == "、" ? 0 : 1)
        }
        return ChibiLayer1(symbols: symbols + ["_", "<eos>"], pitch: pitch + [0, 0])
    }

    private func vowelCounts(_ sentence: String) throws -> [Int] {
        try frontend.utterances(of: sentence, maxTokens: 20, pitchLevels: 4, read: Self.fakeRead)
            .map { $0.ids.filter { $0 == 8 }.count }
    }

    @Test func splitsASentenceLongerThanMaxTokensLessTwelve() throws {
        // maxTokens 20 leaves 8 ids: <bos>, the vowels, _, <eos>.
        #expect(try vowelCounts("あいう") == [3])
        #expect(try vowelCounts("あいうえおかき") == [4, 3])
        #expect(try vowelCounts("あいう、えおかきく") == [3, 5])
        #expect(try vowelCounts("あいうえおかきくけこさしすせそ") == [4, 4, 4, 3])
        #expect(try vowelCounts("×") == [])
    }

    @Test func readsTheNormalizedTrimmedSentence() throws {
        var read: [String] = []
        _ = try frontend.utterances(of: " ｶﾞｷﾞ\u{3000}", maxTokens: 20, pitchLevels: 4) {
            read.append($0)
            return Self.fakeRead($0)
        }
        #expect(read == ["ガギ"])
        #expect(try vowelCounts(" ｶﾞｷﾞ ") == [2])
    }

    /// String equality is canonical equivalence, so only the scalars tell ガ from カ + U+3099.
    @Test func readsComposedScalarsAsJSNormalizeNFKC() throws {
        var scalars: [[Unicode.Scalar]] = []
        _ = try frontend.utterances(of: " ｶﾞｷﾞ\u{3000}", maxTokens: 20, pitchLevels: 4) {
            scalars.append(Array($0.unicodeScalars))
            return Self.fakeRead($0)
        }
        #expect(scalars == [["\u{30AC}", "\u{30AE}"]])
    }

    @Test func limitsThePeakOfTheWholeClip() {
        var loud: [Float] = [0.5, -1.98, 0.99]
        ChibiFrontend.limitPeak(&loud)
        #expect(loud.map { ($0 * 1000).rounded() / 1000 } == [0.25, -0.99, 0.495])
        var quiet: [Float] = [0.5, -0.99]
        ChibiFrontend.limitPeak(&quiet)
        #expect(quiet == [0.5, -0.99])
    }

    // MARK: sentences / finished / shorter

    static let sentenceCases: [(String, [String])] = [
        ("今日は晴れ。明日は雨！本当？", ["今日は晴れ。", "明日は雨！", "本当？"]),
        ("「行こう！」と彼は言った。次へ。", ["「行こう！」と彼は言った。", "次へ。"]),
        ("１．５倍になった。すごい", ["１．５倍になった。", "すごい"]),
        ("えーっと……そうですね。", ["えーっと……", "そうですね。"]),
        ("行こう！？\u{3000}うん。", ["行こう！？", "うん。"]),
        ("line1\nline2\r\n\r\nline3。", ["line1", "line2", "line3。"]),
        ("。。。テスト", ["テスト"]),
        ("Hello world. Next? Yes!", ["Hello world. Next?", "Yes!"]),
        ("\u{FEFF}先頭にBOM。", ["先頭にBOM。"]),
        ("（括弧の中。まだ続く）終わり。", ["（括弧の中。まだ続く）終わり。"]),
        ("数字3.14と１．５。", ["数字3.14と１．５。"]),
        ("😀絵文字です。次。", ["😀絵文字です。", "次。"]),
        ("", []),
        ("   ", []),
        ("はい。」」次の文。", ["はい。」」", "次の文。"]),
        ("それで、\t  えっと 。", ["それで、 えっと 。"]),
        ("『二重。』そして“引用。”", ["『二重。』そして“引用。”"]),
        ("うん\n？", ["うん？"]),
    ]

    @Test(arguments: ChibiFrontendTests.sentenceCases)
    func splitsSentencesAsFrontendJS(text: String, expected: [String]) {
        #expect(ChibiFrontend.sentences(text) == expected)
    }

    static let finishedCases: [(String, String)] = [
        ("こんにちは", "こんにちは。"),
        ("こんにちは。", "こんにちは。"),
        ("行こう」", "行こう」。"),
        ("そうですね  ", "そうですね。"),
        ("「」", "「」。"),
        ("」", "」。"),
        ("", ""),
        ("   ", "   "),
        ("はい、", "はい、"),
        ("😀", "😀。"),
        ("テスト!", "テスト!"),
        ("終わり…\n", "終わり…\n"),
        ("そう，", "そう，"),
    ]

    @Test(arguments: ChibiFrontendTests.finishedCases)
    func finishesTextAsFrontendJS(text: String, expected: String) {
        #expect(ChibiFrontend.finished(text) == expected)
    }

    static let shorterCases: [(String, [String])] = [
        ("あいう、えお、かき", ["あいう、", "えお、", "かき"]),
        ("あいうえお", ["あいう", "えお"]),
        ("あ", []),
        ("", []),
        ("あい", ["あ", "い"]),
        ("a;b:c,d", ["a;", "b:", "c,", "d"]),
        ("、先頭", ["、", "先頭"]),
        ("末尾、", ["末尾", "、"]),
        ("😀😀😀", ["😀😀", "😀"]),
        ("一つ；二つ：三つ", ["一つ；", "二つ：", "三つ"]),
    ]

    @Test(arguments: ChibiFrontendTests.shorterCases)
    func shortensTextAsFrontendJS(text: String, expected: [String]) {
        #expect(ChibiFrontend.shorter(text) == expected)
    }
}
