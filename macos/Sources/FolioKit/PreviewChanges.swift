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
        /// Whether something explains the run.
        public let state: ChangeState
        /// The lines of the file the run is (a deletion has none), and the committed lines it replaces.
        public let lineRange: Range<Int>
        public let committedRange: Range<Int>

        public init(
            range: NSRange,
            kind: LineChange.Kind,
            id: Int = 0,
            committed: String = "",
            source: NSRange = NSRange(location: 0, length: 0),
            line: Int = 1,
            lines: Int = 0,
            state: ChangeState = .unreviewed,
            lineRange: Range<Int> = 0..<0,
            committedRange: Range<Int> = 0..<0
        ) {
            self.range = range
            self.kind = kind
            self.id = id
            self.committed = committed
            self.source = source
            self.line = line
            self.lines = lines
            self.state = state
            self.lineRange = lineRange
            self.committedRange = committedRange
        }

        /// The same run, shown at `range`.
        public func shown(at range: NSRange) -> Run {
            Run(
                range: range,
                kind: kind,
                id: id,
                committed: committed,
                source: source,
                line: line,
                lines: lines,
                state: state,
                lineRange: lineRange,
                committedRange: committedRange
            )
        }

        /// The same run, in `state`.
        func with(state: ChangeState) -> Run {
            Run(
                range: range,
                kind: kind,
                id: id,
                committed: committed,
                source: source,
                line: line,
                lines: lines,
                state: state,
                lineRange: lineRange,
                committedRange: committedRange
            )
        }

        /// Whether one of `marks` (where the reader's marks of changes as reviewed are in `markdown`) is on the run:
        /// it touches the run's words, or for text taken out, holds the point where it was. Blank space beside
        /// a mark counts as part of it. A mark is of the text it was made on, so one on text that has changed
        /// since is not found, and does not count.
        public func isMarked(by marks: [NSRange], in markdown: String) -> Bool {
            guard !marks.isEmpty else { return false }
            let text = markdown as NSString
            let words = text.trimmingBlanks(source)
            return marks.contains { mark in
                let marked = text.includingBlanks(around: mark)
                return words.length > 0
                    ? NSIntersectionRange(marked, words).length > 0
                    : (marked.location <= source.location && source.location <= marked.upperBound)
            }
        }

        /// The index of the one of `edits` (where accepted suggestions put their text in `markdown`) that explains
        /// the run: every word it took out and every word it has that is new is inside an edit. Blank space beside
        /// an edit counts as part of it. Nil when something in the run is not an edit's.
        func explainer(among edits: [NSRange], in markdown: String) -> Int? {
            guard !edits.isEmpty else { return nil }
            let diff = wordDiff(in: markdown)
            let text = markdown as NSString
            let spans = edits.map { text.includingBlanks(around: $0) }
            func covering(_ range: NSRange) -> Int? {
                spans.firstIndex { $0.location <= range.location && range.upperBound <= $0.upperBound }
            }
            var first: Int?
            for added in diff.added {
                let words = text.trimmingBlanks(added)
                guard words.length > 0 else { continue }
                guard let index = covering(words) else { return nil }
                if first == nil { first = index }
            }
            for removed in diff.removed {
                guard let index = covering(NSRange(location: removed.at, length: 0)) else { return nil }
                if first == nil { first = index }
            }
            return first
        }

        /// What the card says about the run: how many lines it was and is.
        public var summary: String {
            ChangeSummary.text(was: Self.countLines(committed), now: lines)
        }

        /// The lines of `text` that are not blank; with none, all of them.
        static func countLines(_ text: String) -> Int {
            let all = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast(
                text.hasSuffix("\n") ? 1 : 0
            )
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
            return WordDiff(
                removed: diff.removed.map { .init(text: $0.text, at: $0.at + source.location, was: $0.was) },
                added: diff.added.map { $0.shifted(by: source.location) }
            )
        }
    }

    /// The runs, in the order of the text. A run with nothing displayed (a blank line, a comment) has none.
    public let runs: [Run]

    /// A file with no changes.
    public static let empty = Self(runs: [])

    public init(runs: [Run]) {
        self.runs = runs
    }

    /// Where `changes` of `markdown` are in `preview`, the rendering of that markdown. `committed` is the
    /// file as committed, which the changes were made against. `accepted` is where the text of accepted
    /// suggestions is in `markdown` (a point for one that took words out): a run they explain is `accepted`. `reviewed`
    /// is where the reader's marks are: a run one is on is `reviewed`.
    public init(
        _ changes: LineChanges,
        committed: String,
        markdown: String,
        preview: PreviewText?,
        accepted: [NSRange] = [],
        reviewed: [NSRange] = []
    ) {
        guard !changes.changes.isEmpty else {
            self.init(runs: [])
            return
        }
        // Where each line starts in the file (UTF-16 offsets), and one past the end.
        let text = markdown as NSString
        var starts = [0]
        for index in 0..<text.length where text.character(at: index) == NSString.lineBreak { starts.append(index + 1) }
        func start(_ line: Int) -> Int { line < starts.count ? starts[line] : text.length }
        let old = LineChanges.lines(committed)
        let now = LineChanges.lines(markdown)
        /// The run of one change as displayed; nil when nothing of it is.
        func run(_ change: LineChange, id: Int) -> Run? {
            let was = change.committed.isEmpty ? "" : old[change.committed].joined(separator: "\n") + "\n"
            let from = start(change.lines.lowerBound)
            if change.kind == .deleted {
                // With no preview (the source) the change is where it is in the file.
                guard let at = preview.map({ $0.displayLocation(forSource: from, end: false) }) ?? from else {
                    return nil
                }
                return Run(
                    range: NSRange(location: at, length: 0),
                    kind: .deleted,
                    id: id,
                    committed: was,
                    source: NSRange(location: from, length: 0),
                    line: change.lines.lowerBound + 1,
                    lines: 0,
                    lineRange: change.lines,
                    committedRange: change.committed
                )
            }
            // To the end of the last line, without its line break.
            let to = max(from, start(change.lines.upperBound) - (change.lines.upperBound < starts.count ? 1 : 0))
            let inFile = NSRange(location: from, length: to - from)
            guard let shown = preview.map({ $0.displayRange(forSource: inFile) }) ?? inFile else { return nil }
            let through = start(change.lines.upperBound)
            let lines = text.substring(with: NSRange(location: from, length: through - from))
            return Run(
                range: shown,
                kind: change.kind,
                id: id,
                committed: was,
                source: NSRange(location: from, length: through - from),
                line: change.lines.lowerBound + 1,
                lines: Run.countLines(lines),
                lineRange: change.lines,
                committedRange: change.committed
            )
        }
        // What explains each change on its own first, so that an edit the reader accepted is not lost in the
        // unreviewed ones beside it...
        var groups: [(change: LineChange, state: ChangeState)] = []
        for change in changes.changes {
            var state = ChangeState.unreviewed
            if !(accepted.isEmpty && reviewed.isEmpty), let alone = run(change, id: 0) {
                if let by = alone.explainer(among: accepted, in: markdown) {
                    state = .accepted(by: by)
                } else if alone.isMarked(by: reviewed, in: markdown) {
                    state = .reviewed
                }
            }
            // ...and runs of the same kind with only blank lines between them are one: an edit over several
            // paragraphs is one change, not one for each paragraph.
            if let last = groups.last, last.state == state,
                now[last.change.lines.upperBound..<change.lines.lowerBound].allSatisfy({ $0.allSatisfy(\.isWhitespace) }
                )
            {
                groups[groups.count - 1] = (
                    LineChange(
                        lines: last.change.lines.lowerBound..<change.lines.upperBound,
                        committed: last.change.committed.lowerBound..<change.committed.upperBound
                    ), state
                )
            } else {
                groups.append((change, state))
            }
        }
        self.init(
            runs: groups.enumerated().compactMap { id, group in run(group.change, id: id)?.with(state: group.state) }
        )
    }

    /// How many runs nothing explains yet.
    public var unreviewed: Int { runs.filter { $0.state == .unreviewed }.count }

    /// The runs as lines of a file with `lineCount` lines, for the source's gutter: the same runs, merged the same way.
    public func lineChanges(lineCount: Int) -> LineChanges {
        LineChanges(
            changes: runs.map { LineChange(lines: $0.lineRange, committed: $0.committedRange) },
            lineCount: lineCount
        )
    }

    /// The run `id`.
    public func run(id: Int) -> Run? { runs.first { $0.id == id } }

    /// What to write down to mark `run` as reviewed: the rendered words of its lines and the words before them, as a
    /// comment's selection is; no words for text taken out, only the words before the gap. Nil when nothing of it
    /// shows.
    public static func reviewMark(of run: Run, in markdown: String) -> TextPlace? {
        let text = markdown as NSString
        let words = text.trimmingBlanks(run.source)
        if words.length > 0, let found = try? Rust.renderedSelection(doc: markdown, range: words) {
            return TextPlace(contextBefore: found.contextBefore, target: found.target)
        }
        // Text taken out: the words just before the gap are all there is to find it by.
        let gap = NSRange(location: run.source.location, length: 0)
        guard let point = try? Rust.renderedSelection(doc: markdown, range: gap), !point.contextBefore.isEmpty else {
            return nil
        }
        return TextPlace(contextBefore: point.contextBefore, target: nil)
    }

    /// The next (or previous) run to look at after the run `id`, round the ends; with no `id`, after (or before) the
    /// displayed `caret`. Runs that are explained are passed over while any is not. Nil with no runs.
    public func step(from id: Int?, caret: Int, forward: Bool) -> Run? {
        let candidates = runs.contains { $0.state == .unreviewed } ? runs.filter { $0.state == .unreviewed } : runs
        guard !candidates.isEmpty else { return nil }
        if let id, let index = runs.firstIndex(where: { $0.id == id }) {
            let here = runs[index].range.location
            return forward
                ? (candidates.first { $0.range.location > here && $0.id != id } ?? candidates.first)
                : (candidates.last { $0.range.location < here && $0.id != id } ?? candidates.last)
        }
        return forward
            ? (candidates.first { $0.range.location > caret } ?? candidates.first)
            : (candidates.last { $0.range.location < caret } ?? candidates.last)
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
    /// The words for `was` lines that are `now` lines.
    public static func text(was: Int, now: Int) -> String {
        func lines(_ count: Int) -> String { count == 1 ? "1 line" : "\(count) lines" }
        if was == 0 { return "\(lines(now)) added" }
        if now == 0 { return "\(lines(was)) removed" }
        return was == now ? "\(lines(now)) changed" : "\(lines(was)) became \(now)"
    }
}

/// Whether anything explains a changed run.
public enum ChangeState: Equatable, Sendable {
    /// Changed on disk, and nothing says why.
    case unreviewed
    /// Every change in the run is the text of an accepted suggestion; `by` is its index in the list the
    /// run was checked against.
    case accepted(by: Int)
    /// The reader marked it reviewed (Keep): a mark in the sidecar on the run's text, which lapses when the text
    /// changes again.
    case reviewed
}

/// A place in the text as the sidecar has it, to find it by.
public struct TextPlace: Equatable {
    /// The rendered words just before it.
    public let contextBefore: String
    /// The words themselves; nil for a point, where words were taken out.
    public let target: String?

    /// Whether a mark of a change as reviewed with these words, found at `place`, is on the text it was made on. One
    /// that fits several places may be on another copy, unless it was made at the start of the file: only there does
    /// it have less than the usual 30 characters before it, and the first place is the one.
    public func marks(_ place: Rust.Place) -> Bool {
        !place.isAmbiguous || contextBefore.unicodeScalars.count < 30
    }
}

extension Annotation {
    /// What a mark of a change as reviewed holds, to find it by: the rendered words before the text and the text
    /// itself (nil for a change that took words out: the point). Nil for anything else.
    public var reviewMark: TextPlace? {
        guard resolved, kind == .reviewed else { return nil }
        return TextPlace(contextBefore: contextBefore, target: target)
    }

    /// What an accepted suggestion left in the file, to find it by: the rendered words before it and the text it
    /// put in (nil for one that took words out: the point where they were). Nil for what changes nothing
    /// (a comment, a highlight) and for a suggestion that was not accepted.
    public var acceptedEdit: TextPlace? {
        guard resolved, resolvedAs == "accepted" else { return nil }
        switch kind {
        case .replace, .insert:
            guard let replacement, !replacement.isEmpty else { return nil }
            return TextPlace(contextBefore: contextBefore, target: replacement)
        case .delete: return TextPlace(contextBefore: contextBefore, target: nil)
        default: return nil
        }
    }
}
