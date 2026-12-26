import AppKit
import FolioKit

/// What the sidecar says about the changes since the last commit, found in a text: where the suggestions accepted in
/// this file put their text, and where the reader's marks of changes as reviewed are. Found the way annotations are
/// anchored (libfolio), by the preview and by the source alike, so both give a change the same state.
@MainActor
struct ChangeExplanations {
    /// Each accepted suggestion with where its text is in the file now, in the order `PreviewChanges.Run.state` counts. One
    /// whose text fits several places is left out: it may not be what changed there.
    private(set) var accepted: [(annotation: Annotation, range: NSRange)] = []
    /// Each mark with where its text is, or for text taken out, the point.
    private(set) var reviewed: [(annotation: Annotation, range: NSRange)] = []

    var acceptedRanges: [NSRange] { accepted.map(\.range) }
    var reviewedRanges: [NSRange] { reviewed.map(\.range) }

    init() {}

    init(accepted suggestions: [Annotation], reviewed marks: [Annotation], in markdown: String) {
        let edits: [Annotation] = suggestions.compactMap { annotation in
            guard let edit = annotation.acceptedEdit else { return nil }
            var item = annotation
            item.target = edit.target
            return item
        }
        if !edits.isEmpty {
            let found = TextSurface.anchor(edits, in: markdown)
            accepted = edits.compactMap { edit in
                guard let place = found[edit.id], !place.isAmbiguous else { return nil }
                return (edit, place.range)
            }
        }
        let marks = marks.filter { $0.reviewMark != nil }
        if !marks.isEmpty {
            let found = TextSurface.anchor(marks, in: markdown)
            reviewed = marks.compactMap { mark in
                guard let place = found[mark.id], mark.reviewMark?.marks(place) == true else { return nil }
                return (mark, place.range)
            }
        }
    }

    /// The sidecar entry that marks `run` as reviewed, to take the mark off.
    func markID(of run: PreviewChanges.Run, in markdown: String) -> String? {
        reviewed.first { run.isMarked(by: [$0.range], in: markdown) }?.annotation.id
    }

    /// How the card of `run` says it is explained.
    func state(of run: PreviewChanges.Run, in markdown: String) -> ChangeAnchor.State {
        switch run.state {
        case .unreviewed: return .unreviewed
        case .accepted(let edit):
            return .accepted(by: edit < accepted.count ? accepted[edit].annotation.author : "an agent")
        case .reviewed: return .reviewed(mark: markID(of: run, in: markdown))
        }
    }
}
