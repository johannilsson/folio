import Foundation

/// Reviewing the changes since the last commit, in the preview and the source alike: which runs
/// (`PreviewChanges.Run.id`) are open in place, and where the caret and Go ▸ Next Change take the reader. The
/// preview places a run by its displayed `range`, the source by its lines in the file (`source`): `place` says which.
public struct ChangeReview: Equatable {
    /// The runs that are open.
    public private(set) var open: Set<Int> = []

    public init() {}

    /// A run's bar was tapped, or Go ▸ Toggle Change: the run `id` opens, or closes; the others stay as they are.
    public mutating func toggle(_ id: Int) {
        open.formSymmetricDifference([id])
    }

    /// The run `id` opens and the others close.
    public mutating func openOnly(_ id: Int) {
        open = [id]
    }

    /// Every run closes.
    public mutating func closeAll() {
        open = []
    }

    /// View ▸ Show All Changes: every run of `changes` opens, or, when they all are open already, they all close.
    public mutating func toggleAll(_ changes: PreviewChanges) {
        open = isShowingAll(changes) ? [] : Set(changes.runs.map(\.id))
    }

    /// Whether every run of `changes` is open (and there is one): the menu then says Hide All Changes.
    public func isShowingAll(_ changes: PreviewChanges) -> Bool {
        !changes.runs.isEmpty && open == Set(changes.runs.map(\.id))
    }

    /// Go ▸ Next Change and Previous Change: the run to open next, from the last (or first) one open, or with none
    /// open from the `caret`; round the ends (`PreviewChanges.step`).
    public func step(_ changes: PreviewChanges, caret: Int, forward: Bool) -> PreviewChanges.Run? {
        changes.step(from: forward ? open.max() : open.min(), caret: caret, forward: forward)
    }

    /// The run the `caret` is in (or just after the end of), or else the next one after it; nil with no runs.
    public static func atCaret(_ caret: Int, in changes: PreviewChanges, place: KeyPath<PreviewChanges.Run, NSRange>)
        -> PreviewChanges.Run?
    {
        changes.runs.first { NSLocationInRange(caret, $0[keyPath: place]) || caret == $0[keyPath: place].upperBound }
            ?? changes.step(from: nil, caret: caret, forward: true)
    }

    /// After a change was kept: the next run nothing explains, from `location` on; nil when none is left.
    public static func nextUnreviewed(_ changes: PreviewChanges, after location: Int) -> PreviewChanges.Run? {
        guard changes.unreviewed > 0 else { return nil }
        return changes.step(from: nil, caret: location, forward: true)
    }
}
