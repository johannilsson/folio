import Foundation

/// How the text of one changed run differs from what was committed there, word by word: the words that
/// were taken out and where they were, and the words that are new. What the preview shows in place when a
/// change bar is opened. Offsets are UTF-16, as `NSRange`.
public struct WordDiff: Equatable, Sendable {
    /// Committed words that are gone: `text` was just before offset `at` of the text now.
    public struct Removed: Equatable, Sendable {
        public let text: String
        public let at: Int

        public init(text: String, at: Int) {
            self.text = text
            self.at = at
        }
    }

    /// The words taken out, in the order of the text.
    public let removed: [Removed]
    /// The words that are new, in the order of the text; neighbours are one range.
    public let added: [NSRange]

    public init(removed: [Removed], added: [NSRange]) {
        self.removed = removed
        self.added = added
    }

    /// A token is a run of letters and digits, a run of white space, or one other character.
    private static func tokens(_ text: String) -> [(text: String, at: Int)] {
        var result: [(text: String, at: Int)] = []
        var offset = 0
        var current = ""
        var currentAt = 0
        var kind = 0 // 1 word, 2 space, 0 none
        func flush() {
            if !current.isEmpty { result.append((current, currentAt)) }
            current = ""
            kind = 0
        }
        for character in text {
            let next = character.isLetter || character.isNumber ? 1 : (character.isWhitespace ? 2 : 0)
            if next == 0 || next != kind { flush() }
            if current.isEmpty { currentAt = offset }
            current.append(character)
            kind = next
            if next == 0 { flush() }
            offset += String(character).utf16.count
        }
        flush()
        return result
    }

    /// The difference between the `committed` text of a run and what is there `now`.
    public init(committed: String, now: String) {
        let old = Self.tokens(committed), new = Self.tokens(now)
        var ids: [String: Int] = [:]
        func id(_ token: (text: String, at: Int)) -> Int {
            if let known = ids[token.text] { return known }
            ids[token.text] = ids.count
            return ids.count - 1
        }
        let alike = LineChanges.matches(old.map(id), new.map(id))
        var removed: [Removed] = []
        var added: [NSRange] = []
        let end = now.utf16.count
        // Walks the gaps between the words alike; the last gap runs to the end of both.
        var (fromA, fromB) = (0, 0)
        for (a, b) in alike + [(old.count, new.count)] {
            if a > fromA {
                removed.append(Removed(text: old[fromA..<a].map(\.text).joined(), at: fromB < new.count ? new[fromB].at : end))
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

    /// Taken-out markdown as the preview would show it: without the markers of headings, list items and
    /// quotes or the stars and backticks of emphasis, and without blank lines. A text that ended a line
    /// still does.
    public static func shown(_ markdown: String) -> String {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var text = String(line)
            text = text.replacingOccurrences(of: #"^\s*(#{1,6}\s+|[-*+]\s+|>\s*|\d+\.\s+)"#, with: "", options: .regularExpression)
            for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
            return text
        }
        let kept = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        return markdown.hasSuffix("\n") && !kept.isEmpty ? kept + "\n" : kept
    }
}
