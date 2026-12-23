import Foundation

/// How the text of one changed run differs from what was committed there, word by word: the words that
/// were taken out and where they were, and the words that are new. What the preview shows in place when a
/// change bar is opened. Offsets are UTF-16, as `NSRange`.
public struct WordDiff: Equatable, Sendable {
    /// Committed words that are gone: `text` was just before offset `at` of the text now.
    public struct Removed: Equatable, Sendable {
        public let text: String
        public let at: Int
        /// Where the words are in the committed text.
        public let was: Int

        public init(text: String, at: Int, was: Int = 0) {
            self.text = text
            self.at = at
            self.was = was
        }

        public static func == (a: Removed, b: Removed) -> Bool { a.text == b.text && a.at == b.at }
    }

    /// The words taken out, in the order of the text.
    public let removed: [Removed]
    /// The words that are new, in the order of the text; neighbours are one range.
    public let added: [NSRange]

    public init(removed: [Removed], added: [NSRange]) {
        self.removed = removed
        self.added = added
    }

    /// A run of letters and digits, a run of white space, or one other character, and where it starts.
    private struct Token {
        let text: String
        let at: Int
    }

    /// What a character makes a token with: neighbours of the same kind are one token, but `other`s are one each.
    private enum Kind {
        case word, space, other

        init(_ character: Character) {
            if character.isLetter || character.isNumber {
                self = .word
            } else {
                self = character.isWhitespace ? .space : .other
            }
        }
    }

    private static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        var offset = 0
        var current = ""
        var currentAt = 0
        var kind = Kind.other
        func flush() {
            if !current.isEmpty { result.append(Token(text: current, at: currentAt)) }
            current = ""
        }
        for character in text {
            let next = Kind(character)
            if next == .other || next != kind { flush() }
            if current.isEmpty { currentAt = offset }
            current.append(character)
            kind = next
            offset += character.utf16.count
        }
        flush()
        return result
    }

    /// The difference between the `committed` text of a run and what is there `now`.
    public init(committed: String, now: String) {
        let old = Self.tokens(committed)
        let new = Self.tokens(now)
        var ids: [String: Int] = [:]
        func id(_ token: Token) -> Int {
            if let known = ids[token.text] { return known }
            ids[token.text] = ids.count
            return ids.count - 1
        }
        let alike = Self.cleaned(
            LineChanges.matches(old.map(id), new.map(id)),
            old: old.map(\.text),
            new: new.map(\.text)
        )
        var removed: [Removed] = []
        var added: [NSRange] = []
        let end = now.utf16.count
        // Walks the gaps between the words alike; the last gap runs to the end of both.
        var (fromA, fromB) = (0, 0)
        for (a, b) in alike + [(old.count, new.count)] {
            if a > fromA {
                removed.append(
                    Removed(
                        text: old[fromA..<a].map(\.text).joined(),
                        at: fromB < new.count ? new[fromB].at : end,
                        was: old[fromA].at
                    )
                )
            }
            if b > fromB {
                let from = new[fromB].at
                let to = b < new.count ? new[b].at : end
                // A gap that starts where the last range ended is one range with it.
                if let last = added.last, last.upperBound == from {
                    added[added.count - 1] = NSRange(location: last.location, length: to - last.location)
                } else {
                    added.append(NSRange(location: from, length: to - from))
                }
            }
            fromA = a + 1
            fromB = b + 1
        }
        self.init(removed: removed, added: added)
    }

    /// Drops the words alike that are no longer than the edits on both sides of them: a rewritten sentence that
    /// happens to share "the" and "after" with the one it replaces is one edit, not a scatter of struck and
    /// underlined words. A match with no edit on one side (at the start or the end of the text) stays.
    static func cleaned(_ pairs: [(Int, Int)], old: [String], new: [String]) -> [(Int, Int)] {
        var pairs = pairs
        func length(_ tokens: ArraySlice<String>) -> Int { tokens.reduce(0) { $0 + $1.utf16.count } }
        while !pairs.isEmpty {
            // Runs of words that are alike one after the other, as ranges of `pairs`.
            var runs: [Range<Int>] = []
            var start = 0
            for index in 1...pairs.count
            where index == pairs.count || pairs[index].0 != pairs[index - 1].0 + 1
                || pairs[index].1 != pairs[index - 1].1 + 1
            {
                runs.append(start..<index)
                start = index
            }
            var drop: Range<Int>?
            for (number, run) in runs.enumerated() {
                let first = pairs[run.lowerBound]
                let last = pairs[run.upperBound - 1]
                let before =
                    number > 0
                    ? (pairs[runs[number - 1].upperBound - 1].0 + 1, pairs[runs[number - 1].upperBound - 1].1 + 1)
                    : (0, 0)
                let after = number + 1 < runs.count ? pairs[runs[number + 1].lowerBound] : (old.count, new.count)
                let deletedBefore = length(old[before.0..<first.0])
                let insertedBefore = length(new[before.1..<first.1])
                let deletedAfter = length(old[(last.0 + 1)..<after.0])
                let insertedAfter = length(new[(last.1 + 1)..<after.1])
                guard deletedBefore + insertedBefore > 0, deletedAfter + insertedAfter > 0 else { continue }
                // A line break that both have stays: the edits on either side of it are on different lines.
                guard !old[first.0...last.0].contains(where: { $0.contains("\n") }) else { continue }
                let alike = length(old[first.0...last.0])
                if alike <= max(deletedBefore, insertedBefore), alike <= max(deletedAfter, insertedAfter) {
                    drop = run
                    break
                }
            }
            guard let drop else { break }
            pairs.removeSubrange(drop)
        }
        return pairs
    }

    /// `ranges` of `text` without the blank space at their ends and cut at line breaks: what an underline is drawn
    /// under, which should not run along a line break to the edge of the text.
    public static func words(in ranges: [NSRange], of text: String) -> [NSRange] {
        let string = text as NSString
        var result: [NSRange] = []
        for range in ranges where range.upperBound <= string.length {
            var from = range.location
            while from < range.upperBound {
                // One line of the range.
                var to = from
                while to < range.upperBound, string.character(at: to) != NSString.lineBreak { to += 1 }
                let words = string.trimmingBlanks(NSRange(location: from, length: to - from))
                if words.length > 0 { result.append(words) }
                from = to + 1
            }
        }
        return result
    }

    /// Taken-out markdown as the preview would show it: without the markers of headings, list items and
    /// quotes or the stars and backticks of emphasis, and without blank lines. A text that ended a line
    /// still does.
    public static func shown(_ markdown: String) -> String {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var text = String(line)
            text = text.replacingOccurrences(
                of: #"^\s*(#{1,6}\s+|[-*+]\s+|>\s*|\d+\.\s+)"#,
                with: "",
                options: .regularExpression
            )
            for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
            return text
        }
        let kept = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        return markdown.hasSuffix("\n") && !kept.isEmpty ? kept + "\n" : kept
    }
}
