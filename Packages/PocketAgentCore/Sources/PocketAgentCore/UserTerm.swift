import Foundation

/// One word the user taught by correcting a record: what the recognizer wrote, and what it should
/// have written (ADR-068). Kept on this device only; the pair itself is never logged (ADR-026).
public struct UserTerm: Codable, Hashable, Sendable, Identifiable {
    public let misrecognition: String
    public let correction: String
    /// A misrecognition has one correction, so it identifies the pair.
    public var id: String { misrecognition }

    static let misrecognitionLengths = 2...20
    static let correctionLengths = 1...30
    /// Short hiragana strings are particles and endings; replacing those everywhere breaks other sentences.
    static let minimumHiraganaLength = 4

    /// Nil when the pair must not be applied to every later recording: too short, too long, only
    /// digits or marks, or an ordinary word a built-in rule already handles by context (企画).
    public init?(misrecognition: String, correction: String) {
        let wrong = misrecognition.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = correction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard wrong != right,
              Self.misrecognitionLengths.contains(wrong.count), Self.correctionLengths.contains(right.count),
              !(wrong + right).contains(where: { $0.isNewline }), wrong.contains(where: { $0.isLetter })
        else { return nil }
        let isHiragana = wrong.allSatisfy { CharacterKind($0) == CharacterKind.hiragana }
        if isHiragana, wrong.count < Self.minimumHiraganaLength { return nil }
        let needsContext = TermCorrector.rules.contains {
            $0.requiredContexts != nil && $0.misrecognition == wrong
        }
        if needsContext { return nil }
        self.misrecognition = wrong
        self.correction = right
    }

    /// `terms` with `new` first. An earlier pair for the same misrecognition is replaced, and the exact
    /// opposite pair is dropped (the user changed their mind).
    public static func adding(_ new: UserTerm, to terms: [UserTerm]) -> [UserTerm] {
        let kept = terms.filter { term in
            let isSameWord = term.misrecognition == new.misrecognition
            let isOpposite = term.misrecognition == new.correction && term.correction == new.misrecognition
            return !isSameWord && !isOpposite
        }
        return [new] + kept
    }

    /// One pass from left to right, the longest match first; replaced text is not looked at again.
    /// Text that already reads as the correction is left alone （露光→露光装置 does not touch 露光装置）.
    static func apply(_ terms: [UserTerm], to text: String) -> (text: String, fired: Int) {
        guard !terms.isEmpty else { return (text, 0) }
        let source = Array(text)
        let pairs: [(wrong: [Character], right: [Character])] = terms
            .map { (wrong: Array($0.misrecognition), right: Array($0.correction)) }
            .sorted { $0.wrong.count > $1.wrong.count }
        var output = ""
        var fired = 0
        var index = 0
        while index < source.count {
            let match = pairs.first { pair in
                hasMatch(pair.wrong, in: source, at: index)
                    && !isInsideCorrection(wrong: pair.wrong, right: pair.right, in: source, at: index)
            }
            if let match {
                output.append(contentsOf: match.right)
                index += match.wrong.count
                fired += 1
            } else {
                output.append(source[index])
                index += 1
            }
        }
        return (output, fired)
    }

    private static func hasMatch(_ word: [Character], in source: [Character], at index: Int) -> Bool {
        guard index >= 0, index + word.count <= source.count else { return false }
        return source[index..<(index + word.count)].elementsEqual(word)
    }

    private static func isInsideCorrection(
        wrong: [Character], right: [Character], in source: [Character], at index: Int
    ) -> Bool {
        guard right.count >= wrong.count else { return false }
        return (0...(right.count - wrong.count)).contains { shift in
            hasMatch(wrong, in: right, at: shift) && hasMatch(right, in: source, at: index - shift)
        }
    }
}

/// Finds the words a person corrected in a record, as pairs worth teaching.
public enum UserTermSuggester {
    public static let maxSuggestions = 3
    /// A longer changed passage is a rewrite, not a corrected word.
    static let maxComparedCharacters = 2000

    /// The original text first: that is where the recognizer's words are.
    public static func suggestions(before: JournalEntry, after: JournalEntry) -> [UserTerm] {
        merged([(before.transcript ?? "", after.transcript ?? ""), (before.body, after.body)])
    }

    public static func suggestions(before: String, after: String) -> [UserTerm] {
        merged([(before, after)])
    }

    private static func merged(_ texts: [(String, String)]) -> [UserTerm] {
        var found: [UserTerm] = []
        for (before, after) in texts {
            for (oldLine, newLine) in changedLines(before, after) {
                for term in correctedWords(Array(oldLine), Array(newLine)) {
                    if found.contains(where: { $0.misrecognition == term.misrecognition }) { continue }
                    found.append(term)
                    if found.count == maxSuggestions { return found }
                }
            }
        }
        return found
    }

    /// Line by line (a meeting has one line per utterance), so a long transcript stays cheap to compare.
    private static func changedLines(_ before: String, _ after: String) -> [(String, String)] {
        let old = before.components(separatedBy: "\n")
        let new = after.components(separatedBy: "\n")
        var changed: [(String, String)] = []
        if old.count == new.count {
            for (oldLine, newLine) in zip(old, new) where oldLine != newLine {
                changed.append((oldLine, newLine))
            }
        } else {
            let shorter = min(old.count, new.count)
            var head = 0
            while head < shorter, old[head] == new[head] { head += 1 }
            var tail = 0
            while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
            let oldPart = old[head..<(old.count - tail)].joined(separator: "\n")
            let newPart = new[head..<(new.count - tail)].joined(separator: "\n")
            changed.append((oldPart, newPart))
        }
        return changed.filter { pair in
            pair.0.count <= maxComparedCharacters && pair.1.count <= maxComparedCharacters
        }
    }

    private enum Piece {
        case same(Character)
        case changed(old: [Character], new: [Character])
    }

    private static func compare(_ old: [Character], _ new: [Character]) -> [Piece] {
        var removed: Set<Int> = []
        var inserted: Set<Int> = []
        for change in new.difference(from: old) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var result: [Piece] = []
        var goneOld: [Character] = []
        var goneNew: [Character] = []
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) {
                goneOld.append(old[i])
                i += 1
            } else if j < new.count, inserted.contains(j) {
                goneNew.append(new[j])
                j += 1
            } else {
                guard i < old.count, j < new.count else { break }
                if !goneOld.isEmpty || !goneNew.isEmpty {
                    result.append(.changed(old: goneOld, new: goneNew))
                    goneOld = []
                    goneNew = []
                }
                result.append(.same(old[i]))
                i += 1
                j += 1
            }
        }
        if !goneOld.isEmpty || !goneNew.isEmpty { result.append(.changed(old: goneOld, new: goneNew)) }
        return result
    }

    /// Each change grown to the whole word around it （先→線 in 先幅 becomes 先幅→線幅）. Words are found
    /// by script: neighbours of the same kind as the changed characters belong to it. Text that was
    /// only added or only removed is not a misrecognized word.
    private static func correctedWords(_ old: [Character], _ new: [Character]) -> [UserTerm] {
        let pieces = compare(old, new)
        var found: [UserTerm] = []
        var consumed = 0
        var index = 0
        while index < pieces.count {
            guard case let .changed(changedOld, changedNew) = pieces[index] else {
                index += 1
                continue
            }
            var wrong = changedOld
            var right = changedNew
            var removedAny = !changedOld.isEmpty
            var insertedAny = !changedNew.isEmpty

            var left = index - 1
            while left >= consumed, case let .same(character) = pieces[left],
                  belongs(character, to: wrong.first ?? right.first) {
                wrong.insert(character, at: 0)
                right.insert(character, at: 0)
                left -= 1
            }
            var next = index + 1
            growing: while next < pieces.count {
                switch pieces[next] {
                case let .same(character):
                    guard belongs(character, to: wrong.last ?? right.last) else { break growing }
                    wrong.append(character)
                    right.append(character)
                case let .changed(moreOld, moreNew):
                    wrong += moreOld
                    right += moreNew
                    removedAny = removedAny || !moreOld.isEmpty
                    insertedAny = insertedAny || !moreNew.isEmpty
                }
                next += 1
            }
            consumed = next
            index = next
            if removedAny, insertedAny,
               let term = UserTerm(misrecognition: String(wrong), correction: String(right)) {
                found.append(term)
            }
        }
        return found
    }

    /// Particles end a word even though they are hiragana like the word itself （ぶどまり|の）.
    private static let particles: Set<Character> = ["は", "が", "を", "に", "の", "で", "と", "へ", "も", "や"]

    private static func belongs(_ character: Character, to neighbour: Character?) -> Bool {
        guard let neighbour, let kind = CharacterKind(character), !particles.contains(character)
        else { return false }
        return CharacterKind(neighbour) == kind
    }
}

enum CharacterKind: Equatable {
    case kanji, hiragana, katakana, latin

    /// Nil for marks, spaces and everything else that never belongs to a word.
    init?(_ character: Character) {
        guard let scalar = character.unicodeScalars.first else { return nil }
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3005: self = .kanji
        case 0x3041...0x3096: self = .hiragana
        case 0x30A1...0x30FA, 0x30FC: self = .katakana
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: self = .latin
        default: return nil
        }
    }
}
