import Foundation

/// How an open change since the last commit is drawn in the source, which shows the file itself: what is new is
/// the file's own text (underlined, and still editable), and what HEAD had is drawn from outside it. Words taken
/// out of the middle of a line are shown struck through just where they were, in the line; whole lines taken out
/// are shown above the line that follows them.
public struct SourceDiff: Equatable, Sendable {
    /// Words HEAD had inside a line: they were just before offset `at` of the file.
    public struct Words: Equatable, Sendable {
        public let at: Int
        public let text: String

        public init(at: Int, text: String) {
            self.at = at
            self.text = text
        }
    }

    /// Whole lines HEAD had, shown before the file's line `line` (from 0).
    public struct Lines: Equatable, Sendable {
        public let line: Int
        public let lines: [String]

        public init(line: Int, lines: [String]) {
            self.line = line
            self.lines = lines
        }
    }

    public let inline: [Words]
    public let whole: [Lines]
    /// The words that are new, in the file's offsets: no blank space, and none across a line break.
    public let added: [NSRange]

    public init(inline: [Words], whole: [Lines], added: [NSRange]) {
        self.inline = inline
        self.whole = whole
        self.added = added
    }

    /// Words taken out are shown inline only up to this long: a longer stretch would make a gap wider than a line.
    public static let longestInline = 32

    /// The difference between the lines `committed` and the lines of `file` that start at offset `start` and are
    /// `now`. Words taken out are inline when they are short, inside a line, and everything else HEAD had on that
    /// line is too; otherwise the whole of HEAD's line is shown above, not part of it inline and the rest above.
    public init(committed: String, now: String, at start: Int, in file: String) {
        let diff = WordDiff(committed: committed, now: now)
        let text = file as NSString
        // HEAD's lines, with where each starts.
        var old: [(text: String, start: Int)] = []
        var lineStart = 0
        for line in committed.components(separatedBy: "\n") {
            old.append((line, lineStart))
            lineStart += line.utf16.count + 1
        }
        /// One stretch of words taken out: where it was in the file, the line of the file that is, the lines of HEAD it
        /// was in, and whether it can only be shown above.
        struct Cut {
            let removed: WordDiff.Removed
            let at: Int
            let line: Int
            let oldLines: [Int]
            let above: Bool
        }
        var cuts: [Cut] = []
        for removed in diff.removed where !removed.text.allSatisfy(\.isWhitespace) {
            let at = removed.at + start
            guard at <= text.length else { continue }
            var line = 0
            for index in 0..<at where text.character(at: index) == NSString.lineBreak { line += 1 }
            let from = removed.was
            let to = removed.was + removed.text.utf16.count
            let oldLines = old.indices.filter { old[$0].start < to && from <= old[$0].start + old[$0].text.utf16.count }
            let startsLine = at == 0 || text.character(at: at - 1) == NSString.lineBreak
            let above = removed.text.contains("\n") || startsLine || removed.text.utf16.count > Self.longestInline
            cuts.append(Cut(removed: removed, at: at, line: line, oldLines: oldLines, above: above))
        }
        // A line of HEAD with anything that can only go above is shown above as a whole.
        let wholeLines = Set(cuts.filter(\.above).flatMap(\.oldLines))
        var inline: [Words] = []
        var whole: [Int: [String]] = [:]
        for cut in cuts where !wholeLines.isDisjoint(with: cut.oldLines) {
            for index in cut.oldLines where wholeLines.contains(index) && !old[index].text.allSatisfy(\.isWhitespace) {
                // Before the line of the file where the first of its words were.
                if !whole.values.contains(where: { $0.contains(old[index].text) }) {
                    whole[cut.line, default: []].append(old[index].text)
                }
            }
        }
        for cut in cuts where wholeLines.isDisjoint(with: cut.oldLines) {
            inline.append(Words(at: cut.at, text: cut.removed.text))
        }
        self.init(
            inline: inline,
            whole: whole.keys.sorted().map { Lines(line: $0, lines: whole[$0] ?? []) },
            added: WordDiff.words(in: diff.added.map { $0.shifted(by: start) }, of: file)
        )
    }
}
