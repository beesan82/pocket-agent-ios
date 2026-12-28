import Foundation

/// Experiment 2 of the term-accuracy work: a guarded correction dictionary
/// that rewrites known misrecognitions in final transcription text. Pure
/// logic in Core so CI can pin the firing rules without the speech engine
/// (spec: docs/superpowers/specs/2026-11-04-term-accuracy-design.md).
///
/// Rules come in two grades. Unconditional rules rewrite strings that are
/// not ordinary Japanese at all （路行装置， ぶどまり）. Context-conditioned
/// rules rewrite a string that is also an ordinary word （企画 = "project",
/// 先幅） only when the text immediately after the occurrence starts with
/// one of the rule's required followings — collocations in which the word
/// functions as the technical term （規格を超える, 規格外, 規格値 for specs;
/// measurement nouns such as のばらつき for line width). 企画 needs more than
/// that, because a plan can be exceeded too （前回の企画を超える反響）: its rule
/// also requires a measurement word in the same sentence (ADR-068). A pair
/// whose condition could not be made this precise would not be registered.
///
/// Words the user taught (`UserTerm`) are applied after the built-in rules,
/// so a person's correction has the last word.
///
/// Correction applies to final results only (callers pass final text;
/// volatile results never reach this type), and the outcome reports counts
/// only — which rules fired how often — so callers can log the counts
/// without ever logging text (ADR-026).
public enum TermCorrector {
    /// One misrecognition → correction rule.
    public struct Rule: Equatable, Sendable {
        /// Stable identifier: keys the per-pair switch and the counts.
        public let id: String
        public let misrecognition: String
        public let correction: String
        /// `nil` for unconditional rules. Otherwise an occurrence is
        /// corrected only when the text right after it starts with one of
        /// these strings.
        public let requiredFollowings: [String]?
        /// `nil` when the followings are enough. Otherwise the sentence
        /// around the occurrence must also contain one of these strings.
        public let requiredContexts: [String]?

        public init(
            id: String, misrecognition: String, correction: String,
            requiredFollowings: [String]? = nil, requiredContexts: [String]? = nil
        ) {
            self.id = id
            self.misrecognition = misrecognition
            self.correction = correction
            self.requiredFollowings = requiredFollowings
            self.requiredContexts = requiredContexts
        }
    }

    /// The corrected text plus firing counts (the only part callers may log).
    public struct Outcome: Equatable, Sendable {
        public let text: String
        public let totalCount: Int
        /// Firings per rule id; rules that never fired are absent.
        public let counts: [String: Int]

        public init(text: String, totalCount: Int, counts: [String: Int]) {
            self.text = text
            self.totalCount = totalCount
            self.counts = counts
        }
    }

    /// The registered pairs, in application order. Seeded from the errors
    /// observed in the fixed-passage C baseline (2026-11-04).
    public static let rules: [Rule] = [
        Rule(id: "exposure", misrecognition: "路行装置", correction: "露光装置"),
        Rule(id: "yield", misrecognition: "ぶどまり", correction: "歩留まり"),
        // 企画 is an ordinary word ("project/plan"), and the followings alone
        // do not tell it apart: 前回の企画を超える反響 and 企画外の出し物 are
        // correct Japanese. So the sentence must also be about a measurement.
        Rule(
            id: "spec", misrecognition: "企画", correction: "規格",
            requiredFollowings: ["を超え", "が超え", "外", "値"],
            requiredContexts: measurementWords),
        // 先幅 has no established meaning of its own; the guard restricts
        // the rewrite to measurement collocations of 線幅 (a measured
        // quantity), which is where the misrecognition was observed.
        Rule(
            id: "line-width", misrecognition: "先幅", correction: "線幅",
            requiredFollowings: ["のばらつき", "の変動", "の均一", "の精度",
                                 "の測定", "の管理", "を測定", "を管理", "がばらつ"]),
    ]

    /// Words that mark a sentence as being about a measured quantity. 先幅 is
    /// the uncorrected form of 線幅 (the spec rule runs first).
    static let measurementWords: [String] = [
        "線幅", "先幅", "膜厚", "寸法", "公差", "測定", "計測", "ばらつき",
    ]
    /// How far from an occurrence a measurement word still counts.
    static let contextCharacters = 40
    /// The key of the user's own words in `Outcome.counts`.
    public static let userTermsID = "user"

    /// Applies every enabled rule to `text`, in registration order, then the
    /// user's own words. `precedingText` is what was recognized just before:
    /// the engine may end a final result in mid-sentence, and the context of
    /// a rule can then be in the previous one. It is only read.
    /// `disabledRuleIDs` is the per-pair switch: a rule listed there never
    /// fires (the spec's escape hatch when a context pair over-corrects).
    public static func correct(
        _ text: String, precedingText: String = "", userTerms: [UserTerm] = [],
        disabledRuleIDs: Set<String> = []
    ) -> Outcome {
        var result = text
        var counts: [String: Int] = [:]
        var total = 0
        for rule in rules where !disabledRuleIDs.contains(rule.id) {
            let (replaced, fired) = apply(rule, to: result, precedingText: precedingText)
            result = replaced
            if fired > 0 {
                counts[rule.id] = fired
                total += fired
            }
        }
        let taught = UserTerm.apply(userTerms, to: result)
        if taught.fired > 0 {
            result = taught.text
            counts[userTermsID] = taught.fired
            total += taught.fired
        }
        return Outcome(text: result, totalCount: total, counts: counts)
    }

    /// One left-to-right pass of a single rule over `text`. Occurrences that
    /// fail the context condition are copied through verbatim.
    private static func apply(_ rule: Rule, to text: String, precedingText: String) -> (String, Int) {
        guard !rule.misrecognition.isEmpty else { return (text, 0) }
        var output = ""
        var fired = 0
        var cursor = text.startIndex
        while let found = text.range(of: rule.misrecognition, range: cursor..<text.endIndex) {
            output += text[cursor..<found.lowerBound]
            if fires(rule, at: found, in: text, precedingText: precedingText) {
                output += rule.correction
                fired += 1
            } else {
                output += rule.misrecognition
            }
            cursor = found.upperBound
        }
        output += text[cursor...]
        return (output, fired)
    }

    private static func fires(
        _ rule: Rule, at range: Range<String.Index>, in text: String, precedingText: String
    ) -> Bool {
        let after = text[range.upperBound...]
        if let followings = rule.requiredFollowings,
           !followings.contains(where: { after.hasPrefix($0) }) {
            return false
        }
        guard let contexts = rule.requiredContexts else { return true }
        // The same sentence only, and not further away than `contextCharacters`.
        let before = String(precedingText.suffix(contextCharacters)) + String(text[..<range.lowerBound])
        var left = String(before.suffix(contextCharacters))
        if let end = left.lastIndex(where: { isSentenceEnd($0) }) {
            left = String(left[left.index(after: end)...])
        }
        let right = String(after.prefix(contextCharacters).prefix(while: { !isSentenceEnd($0) }))
        return contexts.contains { left.contains($0) || right.contains($0) }
    }

    private static func isSentenceEnd(_ character: Character) -> Bool {
        character.isNewline || "。！？!?".contains(character)
    }
}
