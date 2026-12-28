import Foundation

/// One run of lines that differ between a file as committed and its text now.
public struct LineChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Lines that are new: none of the committed ones are replaced.
        case added
        /// Lines that take the place of committed ones.
        case changed
        /// Committed lines that are gone: the text now has none in their place.
        case deleted
    }

    /// The lines of the text now (from 0, as `LineChanges.lines` splits it). Empty for a deletion: the
    /// committed lines were taken out just before `lines.lowerBound`.
    public let lines: Range<Int>
    /// The committed lines they replace. Empty for an addition.
    public let committed: Range<Int>

    public init(lines: Range<Int>, committed: Range<Int>) {
        self.lines = lines
        self.committed = committed
    }

    public var kind: Kind { lines.isEmpty ? .deleted : (committed.isEmpty ? .added : .changed) }
}

/// How a file's text differs from its last commit, line by line: what the source's gutter marks, and
/// where Go ▸ Next Change and Previous Change go. Both texts are split at "\n", so a text that ends in a
/// line break has an empty last line, as the line numbers count it.
public struct LineChanges: Equatable, Sendable {
    /// Beyond this many lines added and removed in the part that differs, the diff gives up and marks
    /// that whole part as changed, so typing stays fast in a file rewritten from top to bottom.
    public static let limit = 1000

    /// The runs, in the order of the text.
    public let changes: [LineChange]
    /// How many lines the text now has.
    public let lineCount: Int

    /// No changes: a file outside git, or not committed yet.
    public static let empty = Self(changes: [], lineCount: 0)

    public init(changes: [LineChange], lineCount: Int) {
        self.changes = changes
        self.lineCount = lineCount
    }

    /// The lines of `text`, split at "\n". A text view's string is made native first: splitting it as it comes is
    /// several times slower, and this runs with every key.
    public static func lines(_ text: String) -> [Substring] {
        var text = text
        text.makeContiguousUTF8()
        return text.split(separator: "\n", omittingEmptySubsequences: false)
    }

    /// The runs of lines that differ between `committed` and `now`. With `merging`, runs with only blank lines
    /// between them are one (an edit over several paragraphs); the preview works that out itself, after it knows
    /// what explains each.
    public init(committed: String, now: String, merging: Bool = true) {
        let old = Self.lines(committed)
        let new = Self.lines(now)
        // Each distinct line is a number, so the diff compares numbers.
        var ids: [Substring: Int] = [:]
        func id(_ line: Substring) -> Int {
            if let known = ids[line] { return known }
            ids[line] = ids.count
            return ids.count - 1
        }
        let a = old.map(id)
        let b = new.map(id)
        // The lines alike at the start and at the end are left out of the diff.
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let middleA = Array(a[head..<(a.count - tail)])
        let middleB = Array(b[head..<(b.count - tail)])
        // The lines alike, as pairs of (committed, now), with the last alike at the start and the first
        // alike at the end.
        var pairs = [(head - 1, head - 1)]
        pairs += Self.matches(middleA, middleB).map { ($0.0 + head, $0.1 + head) }
        pairs.append((a.count - tail, b.count - tail))
        var changes: [LineChange] = []
        for index in 1..<pairs.count {
            let (fromA, fromB) = (pairs[index - 1].0 + 1, pairs[index - 1].1 + 1)
            let (toA, toB) = pairs[index]
            if toA > fromA || toB > fromB { changes.append(LineChange(lines: fromB..<toB, committed: fromA..<toA)) }
        }
        // Runs with only blank lines between them are one: an edit over several paragraphs is one change,
        // not one for each paragraph with the unchanged blank lines left between.
        var merged: [LineChange] = []
        for change in changes {
            if merging, let last = merged.last,
                new[last.lines.upperBound..<change.lines.lowerBound].allSatisfy({ $0.allSatisfy(\.isWhitespace) })
            {
                merged[merged.count - 1] = LineChange(
                    lines: last.lines.lowerBound..<change.lines.upperBound,
                    committed: last.committed.lowerBound..<change.committed.upperBound
                )
            } else {
                merged.append(change)
            }
        }
        self.init(changes: merged, lineCount: b.count)
    }

    /// The lines alike in `a` and `b`, as pairs of indexes, in order: the longest such list the diff finds
    /// within `limit` (Myers' greedy diff). None beyond it.
    static func matches(_ a: [Int], _ b: [Int]) -> [(Int, Int)] {
        let n = a.count
        let m = b.count
        guard n > 0, m > 0 else { return [] }
        let most = min(n + m, limit)
        let offset = most + 1
        // v[k + offset]: how far along `a` the furthest path on diagonal k (x - y) has got.
        var v = [Int](repeating: 0, count: 2 * most + 3)
        // What v was before each round, for the diagonals that round could read (-d+1 through d-1).
        var trace: [[Int]] = []
        var found = false
        var rounds = 0
        search: for d in 0...most {
            trace.append(d == 0 ? [] : Array(v[(offset - d + 1)...(offset + d - 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x =
                    k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1])
                    ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= n, y >= m {
                    found = true
                    rounds = d
                    break search
                }
            }
        }
        guard found else { return [] }
        // Back from the end: each round was one line added or removed, after lines alike.
        var pairs: [(Int, Int)] = []
        var x = n
        var y = m
        for d in stride(from: rounds, through: 1, by: -1) {
            let before = trace[d]
            func at(_ k: Int) -> Int { before[k + d - 1] }
            let k = x - y
            let from = k == -d || (k != d && at(k - 1) < at(k + 1)) ? k + 1 : k - 1
            let fromX = at(from)
            let fromY = fromX - from
            // The lines alike after that step.
            let stepX = from == k + 1 ? fromX : fromX + 1
            let stepY = stepX - k
            while x > stepX, y > stepY {
                x -= 1
                y -= 1
                pairs.append((x, y))
            }
            x = fromX
            y = fromY
        }
        // The lines alike before the first step.
        while x > 0, y > 0 {
            x -= 1
            y -= 1
            pairs.append((x, y))
        }
        return pairs.reversed()
    }

    // MARK: what the gutter shows

    /// The added or changed run that `line` is in, if any.
    public func change(onLine line: Int) -> LineChange? {
        var low = 0
        var high = changes.count
        while low < high {
            let mid = (low + high) / 2
            let change = changes[mid]
            if change.lines.isEmpty ? change.lines.lowerBound <= line : change.lines.upperBound <= line {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < changes.count, changes[low].lines.contains(line) else { return nil }
        return changes[low]
    }

    /// Whether committed lines were taken out just before `line`: the gutter draws a wedge at its top
    /// edge. `line` may be `lineCount`, for lines taken out at the end.
    public func deleted(before line: Int) -> Bool {
        changes.contains { $0.kind == .deleted && $0.lines.lowerBound == line }
    }

    /// The line a run is gone to: its first, or for a deletion the line after the gap (the last line,
    /// for one at the end).
    public func line(of change: LineChange) -> Int {
        min(change.lines.lowerBound, max(lineCount - 1, 0))
    }

    /// The next run after `line`, round to the first after the last; nil with none.
    public func next(after line: Int) -> LineChange? {
        changes.first { self.line(of: $0) > line } ?? changes.first
    }

    /// The run before `line`, round to the last before the first; nil with none.
    public func previous(before line: Int) -> LineChange? {
        changes.last { self.line(of: $0) < line } ?? changes.last
    }
}

/// Where git is, without the stand-in `/usr/bin/git` that asks to install Apple's developer tools when
/// they are not there: Homebrew's, then the developer tools' and Xcode's own. Nil with none, and then
/// there are no change marks.
public enum GitBinary {
    /// Where git may be, the best first.
    public static let candidates = [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ]

    /// The first of `candidates` that `exists`.
    public static func find(exists: (String) -> Bool) -> String? {
        candidates.first(where: exists)
    }
}
