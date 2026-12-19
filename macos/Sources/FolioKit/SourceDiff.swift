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

    /// The difference between the lines `committed` and the lines of `file` that start at offset `start` and are
    /// `now`.
    public init(committed: String, now: String, at start: Int, in file: String) {
        let diff = WordDiff(committed: committed, now: now)
        let text = file as NSString
        var inline: [Words] = []
        var whole: [Int: [String]] = [:]
        for removed in diff.removed {
            let at = removed.at + start
            guard at <= text.length else { continue }
            let startsLine = at == 0 || text.character(at: at - 1) == 0x0A
            if !removed.text.contains("\n") && !startsLine {
                // Only blank space taken out leaves nothing to see.
                if !removed.text.allSatisfy(\.isWhitespace) { inline.append(Words(at: at, text: removed.text)) }
                continue
            }
            // The whole of HEAD's lines the words were in, not only the words: a line replaced by another is shown as it was.
            var lines: [String] = []
            var lineStart = 0
            for line in committed.components(separatedBy: "\n") {
                let lineEnd = lineStart + line.utf16.count
                if lineStart < removed.was + removed.text.utf16.count, removed.was <= lineEnd, !line.allSatisfy(\.isWhitespace) { lines.append(line) }
                lineStart = lineEnd + 1
            }
            guard !lines.isEmpty else { continue }
            var line = 0
            for index in 0..<at where text.character(at: index) == 0x0A { line += 1 }
            for shown in lines where !whole[line, default: []].contains(shown) { whole[line, default: []].append(shown) }
        }
        self.init(inline: inline, whole: whole.keys.sorted().map { Lines(line: $0, lines: whole[$0] ?? []) },
                  added: WordDiff.words(in: diff.added.map { NSRange(location: $0.location + start, length: $0.length) }, of: file))
    }
}
