import Foundation

struct SentenceStreamSplitter {
    private static let punctuation: Set<Character> = ["。", "！", "？"]
    private static let closers: Set<Character> = ["」", "』", "）", "】", "”", "’"]
    private var pending = ""
    private var hasBoundary = false

    mutating func append(_ chunk: String) -> [String] {
        var sentences: [String] = []
        for character in chunk {
            let isBoundary = Self.punctuation.contains(character) || character.isNewline
            // Keep one boundary pending across chunks so closing quotes stay with their sentence.
            if hasBoundary, !isBoundary, !Self.closers.contains(character),
               let sentence = flush() {
                sentences.append(sentence)
            }
            pending.append(character)
            hasBoundary = hasBoundary || isBoundary
        }
        return sentences
    }

    mutating func flush() -> String? {
        // Drop leading whitespace and trailing horizontal padding. Keep newline boundaries.
        let text = pending.drop(while: \.isWhitespace)
        let end = text.lastIndex { !$0.isWhitespace || $0.isNewline }
        pending = ""
        hasBoundary = false
        guard let end else { return nil }
        return String(text[...end])
    }

    /// Shortest lead worth synthesizing on its own, counted as spoken text including the comma.
    private static let minimumLeadLength = 8

    /// Splits the first sentence after its first "、" so playback can start from a short segment.
    /// Returns the sentence unchanged when the lead is too short or nothing speakable follows it.
    static func splitLead(_ sentence: String) -> [String] {
        guard let comma = sentence.firstIndex(of: "、") else { return [sentence] }
        let lead = String(sentence[...comma])
        let rest = String(sentence[sentence.index(after: comma)...])
        guard SpeechText.clean(lead).count >= minimumLeadLength,
              rest.contains(where: isSpeakable) else { return [sentence] }
        return [lead, rest]
    }

    /// Removes and returns the pending lead that `splitLead` would cut, as soon as the first speakable
    /// character after the comma has arrived, so nothing waits for the end of the sentence (ADR-066).
    mutating func takeLead() -> String? {
        guard !hasBoundary, let comma = pending.firstIndex(of: "、") else { return nil }
        let rest = pending[pending.index(after: comma)...]
        // Only that first character can settle it; later ones do not change the lead.
        guard let last = rest.last, Self.isSpeakable(last), !rest.dropLast().contains(where: Self.isSpeakable)
        else { return nil }
        let lead = String(pending[...comma].drop(while: \.isWhitespace))
        guard SpeechText.clean(lead).count >= Self.minimumLeadLength else { return nil }
        pending = String(rest)
        return lead
    }

    private static func isSpeakable(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// Cuts the generated chunks into the segments to read aloud, each one as early as possible.
/// Only the first sentence is split: it decides how long the user waits for the first sound (ADR-064).
struct SpeechSegmenter {
    private var splitter = SentenceStreamSplitter()
    private var hasStarted = false
    private var inCodeBlock = false

    mutating func append(_ chunk: String) -> [String] {
        var segments: [String] = []
        for character in chunk {
            for sentence in splitter.append(String(character)) { segments += speakable(sentence) }
            if !hasStarted, !inCodeBlock, let lead = splitter.takeLead() {
                hasStarted = true
                segments.append(lead)
            }
        }
        return segments
    }

    /// The rest of the text, once the generation has ended.
    mutating func flush() -> [String] {
        guard let sentence = splitter.flush() else { return [] }
        return speakable(sentence)
    }

    private mutating func speakable(_ sentence: String) -> [String] {
        guard !isCode(sentence), !SpeechText.clean(sentence).isEmpty else { return [] }
        defer { hasStarted = true }
        return hasStarted ? [sentence] : SentenceStreamSplitter.splitLead(sentence)
    }

    /// Fenced code, including the JSON small models write instead of calling a tool, is not read
    /// (ADR-067). A fence starts a line, so it always starts a sentence here.
    private mutating func isCode(_ sentence: String) -> Bool {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFence = text.hasPrefix("```")
        if inCodeBlock {
            if isFence { inCodeBlock = false }
            return true
        }
        if isFence { inCodeBlock = !text.dropFirst(3).contains("```") }
        return isFence
    }
}

enum SpeechText {
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(?m)^[\t ]*(?:#{1,6}|[-+*]|[0-9]+[.)])[\t ]+"#,
            with: "", options: .regularExpression
        )
        .replacingOccurrences(of: "**", with: "")
        .replacingOccurrences(of: "`", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
