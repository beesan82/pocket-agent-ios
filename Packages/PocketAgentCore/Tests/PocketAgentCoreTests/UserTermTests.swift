import Foundation
import Testing
@testable import PocketAgentCore

struct UserTermTests {
    private func term(_ wrong: String, _ right: String) throws -> UserTerm {
        try #require(UserTerm(misrecognition: wrong, correction: right))
    }

    private func pairs(_ terms: [UserTerm]) -> [String] {
        terms.map { "\($0.misrecognition)→\($0.correction)" }
    }

    // MARK: Which pairs may be taught

    @Test func pairsThatWouldBreakOtherSentencesAreRejected() {
        #expect(UserTerm(misrecognition: "先", correction: "線") == nil)  // one character
        #expect(UserTerm(misrecognition: "です", correction: "でした") == nil)  // an ending
        #expect(UserTerm(misrecognition: "先幅", correction: "先幅") == nil)
        #expect(UserTerm(misrecognition: "先幅", correction: "  ") == nil)
        #expect(UserTerm(misrecognition: "10", correction: "20") == nil)
        #expect(UserTerm(misrecognition: String(repeating: "長", count: 21), correction: "短い") == nil)
        #expect(UserTerm(misrecognition: "ぶどまり", correction: "歩留まり") != nil)
    }

    @Test func aWordThatNeedsContextCannotBeTaughtUnconditionally() {
        // Otherwise one tap would bring back the over-correction ADR-068 removes.
        #expect(UserTerm(misrecognition: "企画", correction: "規格") == nil)
        #expect(UserTerm(misrecognition: "企画値", correction: "規格値") != nil)
    }

    // MARK: Applying

    @Test func taughtWordsAreReplacedEverywhere() throws {
        let result = UserTerm.apply([try term("佐時", "佐事")], to: "佐時さんと佐時です")
        #expect(result.text == "佐事さんと佐事です")
        #expect(result.fired == 2)
        #expect(UserTerm.apply([], to: "佐時").text == "佐時")
    }

    @Test func theLongestWordWinsAndResultsAreNotCorrectedAgain() throws {
        let terms = [try term("先幅", "線幅"), try term("先幅計", "線幅計測器"), try term("線幅", "せんぷく")]
        let result = UserTerm.apply(terms, to: "先幅計と先幅")
        #expect(result.text == "線幅計測器と線幅")
        #expect(result.fired == 2)
    }

    @Test func textThatAlreadyReadsAsTheCorrectionIsLeftAlone() throws {
        let result = UserTerm.apply([try term("露光", "露光装置")], to: "露光の件と露光装置の件")
        #expect(result.text == "露光装置の件と露光装置の件")
        #expect(result.fired == 1)
    }

    @Test func teachingAgainReplacesThePairAndDropsTheOpposite() throws {
        let first = UserTerm.adding(try term("佐時", "佐事"), to: [try term("先幅", "線幅")])
        #expect(pairs(first) == ["佐時→佐事", "先幅→線幅"])
        #expect(pairs(UserTerm.adding(try term("佐時", "佐治"), to: first)) == ["佐時→佐治", "先幅→線幅"])
        #expect(pairs(UserTerm.adding(try term("佐事", "佐時"), to: first)) == ["佐事→佐時", "先幅→線幅"])
    }

    // MARK: Finding corrected words

    @Test func correctedWordsAreFoundWhole() {
        // Only 路行, ぶど and 先 differ, but the words are what is worth remembering.
        let found = UserTermSuggester.suggestions(
            before: "議題は路行装置の納期とぶどまりの改善です。先幅のばらつきが大きい",
            after: "議題は露光装置の納期と歩留まりの改善です。線幅のばらつきが大きい")
        #expect(pairs(found) == ["路行装置→露光装置", "ぶどまり→歩留まり", "先幅→線幅"])
    }

    @Test func ambiguousAndTooShortCorrectionsAreNotOffered() {
        #expect(UserTermSuggester.suggestions(before: "一部で企画を超えた", after: "一部で規格を超えた").isEmpty)
        #expect(UserTermSuggester.suggestions(before: "そうです", after: "そうでした").isEmpty)
    }

    @Test func addedOrRemovedTextIsNotACorrection() {
        #expect(UserTermSuggester.suggestions(before: "装置の納期", after: "露光装置の納期").isEmpty)
        #expect(UserTermSuggester.suggestions(before: "えっと、納期の件", after: "納期の件").isEmpty)
        #expect(UserTermSuggester.suggestions(before: "同じ文", after: "同じ文").isEmpty)
    }

    @Test func linesAreComparedOneByOneEvenWhenOneIsRemoved() {
        let before = "[00:01] 路行装置の納期\n[00:05] はい\n[00:09] 終わります"
        #expect(pairs(UserTermSuggester.suggestions(
            before: before, after: "[00:01] 露光装置の納期\n[00:05] はい\n[00:09] 終わります")) == ["路行装置→露光装置"])
        #expect(pairs(UserTermSuggester.suggestions(
            before: before, after: "[00:01] 露光装置の納期\n[00:09] 終わります")) == ["路行装置→露光装置"])
    }

    @Test func bothTextsOfARecordCountAndRepeatsAreOfferedOnce() {
        let old = JournalEntry(
            createdAt: Date(timeIntervalSince1970: 1), source: .voice, origin: .journal,
            body: "先幅の件と佐時さん", transcript: "先幅の件")
        let new = JournalEntry(
            createdAt: old.createdAt, source: .voice, origin: .journal,
            body: "線幅の件と佐事さん", transcript: "線幅の件")
        #expect(pairs(UserTermSuggester.suggestions(before: old, after: new)) == ["先幅→線幅", "佐時→佐事"])
    }
}
