import Foundation

/// The rules of reviewing the changes since the last commit, shared by the preview and the source: which runs
/// (`PreviewChanges.Run.id`) are open in place, and where the caret and Go ▸ Next Change take the reader. The
/// preview places a run by its displayed `range`, the source by its lines in the file (`source`): `place` says which.
public enum ChangeReview {
    /// A run's bar was tapped, or Go ▸ Toggle Change: the run `id` opens, or closes; the others stay as they are.
    public static func toggled(_ open: Set<Int>, _ id: Int) -> Set<Int> {
        open.symmetricDifference([id])
    }

    /// View ▸ Show All Changes: every run of `ids` opens, or, when they all are open already, they all close.
    public static func showingAll(_ open: Set<Int>, of ids: [Int]) -> Set<Int> {
        isShowingAll(open, of: ids) ? [] : Set(ids)
    }

    /// Whether every run of `ids` is open (and there is one): the menu then says Hide All Changes.
    public static func isShowingAll(_ open: Set<Int>, of ids: [Int]) -> Bool {
        !ids.isEmpty && open == Set(ids)
    }

    /// The run the `caret` is in (or just after the end of), or else the next one after it; nil with no runs.
    public static func atCaret(_ caret: Int, in changes: PreviewChanges, place: KeyPath<PreviewChanges.Run, NSRange>)
        -> PreviewChanges.Run?
    {
        changes.runs.first { NSLocationInRange(caret, $0[keyPath: place]) || caret == $0[keyPath: place].upperBound }
            ?? changes.step(from: nil, caret: caret, forward: true)
    }

    /// Go ▸ Next Change and Previous Change: the run to open next, from the last (or first) one open, or with none
    /// open from the `caret`; round the ends (`PreviewChanges.step`).
    public static func step(_ changes: PreviewChanges, open: Set<Int>, caret: Int, forward: Bool) -> PreviewChanges.Run?
    {
        changes.step(from: forward ? open.max() : open.min(), caret: caret, forward: forward)
    }

    /// After a change was kept: the next run nothing explains, from `location` on; nil when none is left.
    public static func nextUnreviewed(_ changes: PreviewChanges, after location: Int) -> PreviewChanges.Run? {
        guard changes.unreviewed > 0 else { return nil }
        return changes.step(from: nil, caret: location, forward: true)
    }
}
