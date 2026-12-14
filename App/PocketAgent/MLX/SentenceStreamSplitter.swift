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
