import Foundation

/// The lines changed since the last commit (`LineChanges`) as the preview shows them: the bars beside the
/// rendered text, and where Go ▸ Next Change and Previous Change go there.
public struct PreviewChanges: Equatable {
    /// One run as displayed.
    public struct Run: Equatable {
        /// The displayed characters of the run's lines. Empty for a deletion: where the text after the gap starts.
        public let range: NSRange
        public let kind: LineChange.Kind
        /// Which run of `LineChanges` this is: stays the same while the changes do.
        public let id: Int
        /// The committed lines the run replaces, each with its line break. Empty for an addition.
        public let committed: String
        /// The lines of the run in the file, with their line breaks. Empty, at the gap, for a deletion.
        public let source: NSRange
        /// The run's first line in the file (from 1), or for a deletion the line after the gap.
        public let line: Int
        /// How many lines with text the run has now.
        public let lines: Int

        public init(range: NSRange, kind: LineChange.Kind, id: Int = 0, committed: String = "", source: NSRange = NSRange(location: 0, length: 0),
                    line: Int = 1, lines: Int = 0) {
            self.range = range
            self.kind = kind
            self.id = id
            self.committed = committed
            self.source = source
            self.line = line
            self.lines = lines
        }

        /// The same run, shown at `range`.
        public func shown(at range: NSRange) -> Run {
            Run(range: range, kind: kind, id: id, committed: committed, source: source, line: line, lines: lines)
        }

        /// What the card says about the run: how many lines it was and is.
        public var summary: String {
            ChangeSummary.text(was: Self.countLines(committed), now: lines)
        }

        /// The lines of `text` that are not blank; with none, all of them.
        static func countLines(_ text: String) -> Int {
            let all = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast(text.hasSuffix("\n") ? 1 : 0)
            let filled = all.filter { !$0.allSatisfy(\.isWhitespace) }.count
            return filled > 0 ? filled : (text.isEmpty ? 0 : all.count)
        }

        /// `markdown` with this run's lines put back as committed.
        public func reverting(_ markdown: String) -> String {
            let text = markdown as NSString
            guard source.upperBound <= text.length else { return markdown }
            return text.replacingCharacters(in: source, with: committed)
        }

        /// The words of the run that differ from the committed ones, at their offsets in `markdown`.
        public func wordDiff(in markdown: String) -> WordDiff {
            let now = (markdown as NSString).substring(with: source)
            let diff = WordDiff(committed: committed, now: now)
            return WordDiff(removed: diff.removed.map { .init(text: $0.text, at: $0.at + source.location) },
                            added: diff.added.map { NSRange(location: $0.location + source.location, length: $0.length) })
        }
    }

    /// The runs, in the order of the text. A run with nothing displayed (a blank line, a comment) has none.
    public let runs: [Run]

    public static let none = PreviewChanges(runs: [])

    public init(runs: [Run]) {
        self.runs = runs
    }

    /// Where `changes` of `markdown` are in `preview`, the rendering of that markdown. `committed` is the
    /// file as committed, which the changes were made against.
    public init(_ changes: LineChanges, committed: String, markdown: String, preview: PreviewText) {
        guard !changes.changes.isEmpty else {
            self.init(runs: [])
            return
        }
        // Where each line starts in the file (UTF-16 offsets), and one past the end.
        let text = markdown as NSString
        var starts = [0]
        for index in 0..<text.length where text.character(at: index) == 0x0A { starts.append(index + 1) }
        func start(_ line: Int) -> Int { line < starts.count ? starts[line] : text.length }
        let old = LineChanges.lines(committed)
        var runs: [Run] = []
        for (id, change) in changes.changes.enumerated() {
            let was = change.committed.isEmpty ? "" : old[change.committed].joined(separator: "\n") + "\n"
            let from = start(change.lines.lowerBound)
            if change.kind == .deleted {
                guard let at = preview.displayLocation(forSource: from, end: false) else { continue }
                runs.append(Run(range: NSRange(location: at, length: 0), kind: .deleted, id: id, committed: was,
                                source: NSRange(location: from, length: 0), line: change.lines.lowerBound + 1, lines: 0))
            } else {
                // To the end of the last line, without its line break.
                let to = max(from, start(change.lines.upperBound) - (change.lines.upperBound < starts.count ? 1 : 0))
                guard let shown = preview.displayRange(forSource: NSRange(location: from, length: to - from)) else { continue }
                let through = start(change.lines.upperBound)
                let now = text.substring(with: NSRange(location: from, length: through - from))
                runs.append(Run(range: shown, kind: change.kind, id: id, committed: was,
                                source: NSRange(location: from, length: through - from), line: change.lines.lowerBound + 1,
                                lines: Run.countLines(now)))
            }
        }
        self.init(runs: runs)
    }

    /// The run after (or before) the run `id`, round the ends; with no `id`, the next after (or before) the
    /// displayed `caret`. Nil with no runs.
    public func step(from id: Int?, caret: Int, forward: Bool) -> Run? {
        guard let id, let index = runs.firstIndex(where: { $0.id == id }) else {
            return forward ? next(after: caret) : previous(before: caret)
        }
        return runs[(index + (forward ? 1 : runs.count - 1)) % runs.count]
    }

    /// The first run that starts after the displayed `location`, round to the first after the last; nil with none.
    public func next(after location: Int) -> Run? {
        runs.first { $0.range.location > location } ?? runs.first
    }

    /// The last run that starts before the displayed `location`, round to the last before the first; nil with none.
    public func previous(before location: Int) -> Run? {
        runs.last { $0.range.location < location } ?? runs.last
    }
}

/// What a change card says about a run of lines, in counts: "2 lines became 1".
public enum ChangeSummary {
    public static func text(was: Int, now: Int) -> String {
        func lines(_ count: Int) -> String { count == 1 ? "1 line" : "\(count) lines" }
        if was == 0 { return "\(lines(now)) added" }
        if now == 0 { return "\(lines(was)) removed" }
        return was == now ? "\(lines(now)) changed" : "\(lines(was)) became \(now)"
    }
}
