import Foundation

/// The lines changed since the last commit (`LineChanges`) as the preview shows them: the bars beside the
/// rendered text, and where Go ▸ Next Change and Previous Change go there.
public struct PreviewChanges: Equatable {
    /// One run as displayed.
    public struct Run: Equatable {
        /// The displayed characters of the run's lines. Empty for a deletion: where the text after the gap starts.
        public let range: NSRange
        public let kind: LineChange.Kind

        public init(range: NSRange, kind: LineChange.Kind) {
            self.range = range
            self.kind = kind
        }
    }

    /// The runs, in the order of the text. A run with nothing displayed (a blank line, a comment) has none.
    public let runs: [Run]

    public static let none = PreviewChanges(runs: [])

    public init(runs: [Run]) {
        self.runs = runs
    }

    /// Where `changes` of `markdown` are in `preview`, the rendering of that markdown.
    public init(_ changes: LineChanges, markdown: String, preview: PreviewText) {
        guard !changes.changes.isEmpty else {
            self.init(runs: [])
            return
        }
        // Where each line starts in the file (UTF-16 offsets), and one past the end.
        let text = markdown as NSString
        var starts = [0]
        for index in 0..<text.length where text.character(at: index) == 0x0A { starts.append(index + 1) }
        func start(_ line: Int) -> Int { line < starts.count ? starts[line] : text.length }
        var runs: [Run] = []
        for change in changes.changes {
            if change.kind == .deleted {
                guard let at = preview.displayLocation(forSource: start(change.lines.lowerBound), end: false) else { continue }
                runs.append(Run(range: NSRange(location: at, length: 0), kind: .deleted))
            } else {
                // To the end of the last line, without its line break.
                let from = start(change.lines.lowerBound)
                let to = max(from, start(change.lines.upperBound) - (change.lines.upperBound < starts.count ? 1 : 0))
                guard let shown = preview.displayRange(forSource: NSRange(location: from, length: to - from)) else { continue }
                runs.append(Run(range: shown, kind: change.kind))
            }
        }
        self.init(runs: runs)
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
