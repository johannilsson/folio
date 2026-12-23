import FolioKit
import Foundation
import Testing

@Suite struct PreviewChangesTests {
    let committed = "# Title\n\nFirst paragraph.\n\nSecond paragraph.\n"

    private func shown(_ now: String) -> (PreviewChanges, NSString) {
        let preview = PreviewBuilder.build(now, plantUML: false)
        let changes = PreviewChanges(
            LineChanges(committed: committed, now: now, merging: false),
            committed: committed,
            markdown: now,
            preview: preview
        )
        return (changes, preview.text.string as NSString)
    }

    @Test func noChangesShowNothing() {
        #expect(shown(committed).0 == .none)
    }

    @Test func aChangedParagraphIsItsRenderedText() {
        let (changes, text) = shown("# Title\n\nFirst paragraph, edited.\n\nSecond paragraph.\n")
        #expect(changes.runs.count == 1)
        #expect(changes.runs[0].kind == .changed)
        #expect(text.substring(with: changes.runs[0].range) == "First paragraph, edited.")
    }

    @Test func aChangedHeadingLeavesOutItsMarker() {
        let (changes, text) = shown("# New title\n\nFirst paragraph.\n\nSecond paragraph.\n")
        #expect(text.substring(with: changes.runs[0].range) == "New title")
    }

    @Test func anAddedParagraphIsAdded() {
        let (changes, text) = shown("# Title\n\nFirst paragraph.\n\nNew one.\n\nSecond paragraph.\n")
        let added = changes.runs.filter { $0.kind == .added }
        #expect(added.count == 1)
        #expect(text.substring(with: added[0].range).contains("New one."))
    }

    @Test func aDeletedParagraphIsAPointBeforeTheTextAfterIt() {
        let (changes, text) = shown("# Title\n\nSecond paragraph.\n")
        let deleted = changes.runs.filter { $0.kind == .deleted }
        #expect(deleted.count == 1)
        #expect(deleted[0].range.length == 0)
        #expect(text.substring(from: deleted[0].range.location).hasPrefix("Second paragraph."))
    }

    @Test func aRunKnowsItsWordsInTheFile() {
        let now = "# Title\n\nFirst paragraph, edited.\n\nSecond paragraph.\n"
        let (changes, _) = shown(now)
        let diff = changes.runs[0].wordDiff(in: now)
        #expect(changes.runs[0].committed == "First paragraph.\n")
        #expect(diff.added.map { (now as NSString).substring(with: $0) } == [", edited"])
        #expect(diff.removed.isEmpty)
    }

    @Test func aDeletedRunHasTheCommittedLinesToPutBack() {
        let now = "# Title\n\nSecond paragraph.\n"
        let (changes, _) = shown(now)
        let diff = changes.runs[0].wordDiff(in: now)
        #expect(diff.removed.map(\.text) == ["First paragraph.\n\n"])
        #expect(diff.removed[0].at == 9)
    }

    @Test func aRunSaysHowManyLinesItWasAndIs() {
        #expect(shown("# Title\n\nFirst paragraph, edited.\n\nSecond paragraph.\n").0.runs[0].summary == "1 line changed")
        #expect(shown("# Title\n\nSecond paragraph.\n").0.runs[0].summary == "1 line removed")
        #expect(
            shown("# Title\n\nFirst paragraph.\n\nNew one.\n\nAnd another.\n\nSecond paragraph.\n").0.runs[0].summary == "2 lines added"
        )
        #expect(shown("# Title\n\nFirst line\nsecond line.\n\nSecond paragraph.\n").0.runs[0].summary == "1 line became 2")
        #expect(ChangeSummary.text(was: 2, now: 1) == "2 lines became 1")
    }

    @Test func aRunKnowsItsLine() {
        let (changes, _) = shown("# Title\n\nFirst paragraph, edited.\n\nSecond paragraph.\n")
        #expect(changes.runs[0].line == 3)
    }

    @Test func revertingPutsTheCommittedLinesBack() {
        let edited = "# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let (changes, _) = shown(edited)
        #expect(changes.runs.count == 2)
        // Each run undone alone; the other stays.
        #expect(changes.runs[0].reverting(edited) == "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n")
        #expect(changes.runs[1].reverting(edited) == "# New title\n\nFirst paragraph.\n\nSecond paragraph.\n")
        // A deleted paragraph comes back, and one that was added goes.
        let (gone, _) = shown("# Title\n\nSecond paragraph.\n")
        #expect(gone.runs[0].reverting("# Title\n\nSecond paragraph.\n") == committed)
        let added = "# Title\n\nFirst paragraph.\n\nNew one.\n\nSecond paragraph.\n"
        #expect(shown(added).0.runs[0].reverting(added) == committed)
    }

    @Test func anEditOverSeveralParagraphsIsOneRunToPutBackInOneGo() {
        let edited = "# New title\n\nInserted.\n\nFirst paragraph, edited.\n\nSecond paragraph.\n"
        let (changes, _) = shown(edited)
        #expect(changes.runs.count == 1)
        #expect(changes.runs[0].reverting(edited) == committed)
        #expect(changes.runs[0].summary == "2 lines became 3")
    }

    @Test func steppingGoesFromTheOpenRunRoundTheEnds() {
        let (changes, _) = shown("# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n")
        let ids = changes.runs.map(\.id)
        #expect(changes.step(from: ids[0], caret: 0, forward: true)?.id == ids[1])
        #expect(changes.step(from: ids[1], caret: 0, forward: true)?.id == ids[0])
        #expect(changes.step(from: ids[0], caret: 0, forward: false)?.id == ids[1])
        // With none open, from the caret.
        #expect(changes.step(from: nil, caret: 0, forward: true) == changes.next(after: 0))
    }

    // MARK: what explains a run

    private func shown(_ now: String, accepted: [NSRange]) -> PreviewChanges {
        let preview = PreviewBuilder.build(now, plantUML: false)
        return PreviewChanges(
            LineChanges(committed: committed, now: now, merging: false),
            committed: committed,
            markdown: now,
            preview: preview,
            accepted: accepted
        )
    }

    @Test func aRunMadeOfAnAcceptedEditIsAccepted() {
        let now = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let at = (now as NSString).range(of: ", edited")
        #expect(shown(now, accepted: [at]).runs[0].state == .accepted(by: 0))
        // The edit elsewhere explains nothing here.
        #expect(shown(now, accepted: [NSRange(location: 0, length: 5)]).runs[0].state == .unreviewed)
        #expect(shown(now, accepted: []).runs[0].state == .unreviewed)
    }

    @Test func aReplacedWordIsExplainedByTheTextThatTookItsPlace() {
        let now = "# Title\n\nOpening paragraph.\n\nSecond paragraph.\n"
        let at = (now as NSString).range(of: "Opening")
        #expect(shown(now, accepted: [at]).runs[0].state == .accepted(by: 0))
    }

    @Test func aRunWithSomethingElseInItIsNotExplained() {
        // The accepted edit is there, and so is a change of the heading: only the second run is explained.
        let now = "# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let changes = shown(now, accepted: [(now as NSString).range(of: ", edited")])
        #expect(changes.runs.map(\.state) == [.unreviewed, .accepted(by: 0)])
        #expect(changes.unreviewed == 1)
        // And a run in which the accepted edit is only a part.
        let both = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited, and more.\n"
        #expect(shown(both, accepted: [(both as NSString).range(of: ", edited")]).runs[0].state == .unreviewed)
    }

    @Test func anAcceptedEditIsNotLostInTheUnreviewedOnesBesideIt() {
        // The first paragraph is the accepted edit, the second (only a blank line away) is not: two runs.
        let now = "# Title\n\nFirst paragraph, edited.\n\nSecond paragraph, changed by hand.\n"
        let changes = shown(now, accepted: [(now as NSString).range(of: ", edited")])
        #expect(changes.runs.map(\.state) == [.accepted(by: 0), .unreviewed])
        #expect(changes.unreviewed == 1)
        // Two that are both unexplained are one.
        #expect(shown(now, accepted: []).runs.count == 1)
    }

    // MARK: marked reviewed

    private func shown(_ now: String, reviewed: [NSRange], accepted: [NSRange] = []) -> PreviewChanges {
        let preview = PreviewBuilder.build(now, plantUML: false)
        return PreviewChanges(
            LineChanges(committed: committed, now: now, merging: false),
            committed: committed,
            markdown: now,
            preview: preview,
            accepted: accepted,
            reviewed: reviewed
        )
    }

    @Test func aRunWithAMarkOnItsTextIsReviewed() {
        let now = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let text = now as NSString
        #expect(shown(now, reviewed: [text.range(of: "Second paragraph, edited.")]).runs[0].state == .reviewed)
        // A mark on other text, or none, leaves it unreviewed.
        #expect(shown(now, reviewed: [text.range(of: "First paragraph.")]).runs[0].state == .unreviewed)
        #expect(shown(now, reviewed: []).runs[0].state == .unreviewed)
    }

    @Test func aMarkOnAHeadingsWordsCoversTheHeadingWithItsMarker() {
        // The mark is of the rendered words, which start after the `# `.
        let now = "# New title\n\nFirst paragraph.\n\nSecond paragraph.\n"
        #expect(shown(now, reviewed: [(now as NSString).range(of: "New title")]).runs[0].state == .reviewed)
    }

    @Test func aMarkLapsesWhenTheTextChangesAgain() {
        // What the mark was found on is gone from the file: nothing found, nothing marked.
        let now = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited again.\n"
        #expect(shown(now, reviewed: []).runs[0].state == .unreviewed)
    }

    @Test func aParagraphTakenOutIsReviewedByAMarkAtItsPlace() {
        let now = "# Title\n\nSecond paragraph.\n"
        #expect(shown(now, reviewed: [NSRange(location: 9, length: 0)]).runs[0].state == .reviewed)
        #expect(shown(now, reviewed: [NSRange(location: 3, length: 0)]).runs[0].state == .unreviewed)
    }

    @Test func reviewedRunsMergeWithReviewedNeighboursAndNotWithOthers() {
        let now = "# Title\n\nFirst paragraph, edited.\n\nSecond paragraph, edited.\n"
        let text = now as NSString
        // Both marked: one run.
        let both = shown(now, reviewed: [text.range(of: "First paragraph, edited."), text.range(of: "Second paragraph, edited.")])
        #expect(both.runs.map(\.state) == [.reviewed])
        // Only the first: two.
        let first = shown(now, reviewed: [text.range(of: "First paragraph, edited.")])
        #expect(first.runs.map(\.state) == [.reviewed, .unreviewed])
        #expect(first.unreviewed == 1)
    }

    @Test func anAcceptedRunStaysAcceptedWhenItIsAlsoMarked() {
        let now = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let text = now as NSString
        let changes = shown(now, reviewed: [text.range(of: "Second paragraph, edited.")], accepted: [text.range(of: ", edited")])
        #expect(changes.runs[0].state == .accepted(by: 0))
    }

    @Test func steppingPassesOverReviewedRuns() {
        let now = "# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let changes = shown(now, reviewed: [(now as NSString).range(of: "New title")])
        let (title, second) = (changes.runs[0], changes.runs[1])
        #expect(title.state == .reviewed)
        #expect(changes.step(from: title.id, caret: 0, forward: true)?.id == second.id)
        #expect(changes.step(from: second.id, caret: 0, forward: true)?.id == second.id)
    }

    /// What `PreviewView.reviewMark` writes for a run, found again the way the preview finds a mark (libfolio).
    private func markFound(for run: PreviewChanges.Run, in markdown: String) throws -> NSRange? {
        let text = markdown as NSString
        func blank(_ index: Int) -> Bool {
            Unicode.Scalar(text.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
        }
        var (from, to) = (run.source.location, run.source.upperBound)
        while from < to, blank(from) { from += 1 }
        while to > from, blank(to - 1) { to -= 1 }
        var item: [String: Any] = ["id": "mark"]
        if to > from, let found = try Rust.renderedSelection(doc: markdown, range: NSRange(location: from, length: to - from)) {
            item["context_before"] = found.contextBefore
            item["target"] = found.target
        } else {
            let start = max(0, run.source.location - 120)
            let before = try #require(
                try Rust.renderedSelection(doc: markdown, range: NSRange(location: start, length: run.source.location - start))
            )
            item["context_before"] = String((before.contextBefore + before.target).suffix(30))
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: [item]), as: UTF8.self)
        let list =
            try JSONSerialization.jsonObject(with: Data(try Rust.anchor(doc: markdown, itemsJSON: json, raw: true).utf8))
            as? [[String: Any]]
        guard let entry = list?.first, let low = (entry["char_from"] as? NSNumber)?.intValue,
            let high = (entry["char_to"] as? NSNumber)?.intValue
        else { return nil }
        return NSRange(location: low, length: max(0, high - low))
    }

    @Test func aMarkWrittenFromARunFindsTheRunAgain() throws {
        for now in [
            "# New title\n\nFirst paragraph.\n\nSecond paragraph.\n",
            "# Title\n\nFirst paragraph.\n\nSecond **paragraph**, with `code` and a [link](x.md).\n",
            "# Title\n\nSecond paragraph.\n",
        ] {
            let changes = shown(now, reviewed: [])
            #expect(!changes.runs.isEmpty)
            for run in changes.runs {
                let range = try #require(
                    try markFound(for: run, in: now),
                    "no mark found for \(run.committed.debugDescription) in \(now.debugDescription)"
                )
                let after = shown(now, reviewed: [range])
                #expect(after.runs.first { $0.id == run.id }?.state == .reviewed, "\(now.debugDescription) run \(run.id)")
            }
        }
    }

    @Test func aMarkWrittenFromARunLapsesWhenItsTextChanges() throws {
        let now = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let run = try #require(shown(now, reviewed: []).runs.first)
        // The mark is found while the text is as it was...
        let range = try #require(try markFound(for: run, in: now))
        #expect(shown(now, reviewed: [range]).runs[0].state == .reviewed)
        // ...and not once the words it was made on are changed.
        let later = "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited again.\n"
        let json = String(
            decoding: try JSONSerialization.data(withJSONObject: [
                ["id": "mark", "context_before": "First paragraph.", "target": "Second paragraph, edited."] as [String: Any]
            ]),
            as: UTF8.self
        )
        let list =
            try JSONSerialization.jsonObject(with: Data(try Rust.anchor(doc: later, itemsJSON: json, raw: true).utf8)) as? [[String: Any]]
        #expect(list?.first?["char_from"] == nil)
        #expect(shown(later, reviewed: []).runs[0].state == .unreviewed)
    }

    @Test func aMarkSaysWhatToFindItBy() throws {
        let json =
            #"{"version":1,"annotations":[{"id":"a","kind":"reviewed","source":"local","author":"me","context_before":"The ","target":"new words","created":"2026-01-01T00:00:00Z","resolved":true,"resolved_as":"accepted"},"#
            + #"{"id":"b","kind":"reviewed","source":"local","author":"me","context_before":"The ","created":"2026-01-01T00:00:00Z","resolved":true},"#
            + #"{"id":"c","kind":"comment","source":"agent","author":"claude","context_before":"The ","target":"x","comment":"hm","created":"2026-01-01T00:00:00Z","resolved":false}]}"#
        let list = try Sidecar.parse(json).annotations
        #expect(list[0].kind == .reviewed)
        #expect(list[0].reviewMark?.text == "new words")
        // Text taken out: the point only.
        #expect(list[1].reviewMark != nil && list[1].reviewMark?.text == nil)
        #expect(list[2].reviewMark == nil)
        // A mark is never pending: nobody has to deal with it.
        #expect(list.pending.map(\.id) == ["c"])
    }

    @Test func aParagraphTakenOutIsExplainedByTheAcceptedDeletionAtItsPlace() {
        let now = "# Title\n\nSecond paragraph.\n"
        #expect(shown(now, accepted: [NSRange(location: 9, length: 0)]).runs[0].state == .accepted(by: 0))
        #expect(shown(now, accepted: [NSRange(location: 3, length: 0)]).runs[0].state == .unreviewed)
    }

    @Test func steppingPassesOverRunsThatAreExplained() {
        let now = "# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let changes = shown(now, accepted: [(now as NSString).range(of: ", edited")])
        let (title, second) = (changes.runs[0], changes.runs[1])
        #expect(changes.step(from: nil, caret: title.range.upperBound, forward: true)?.id == title.id)
        #expect(changes.step(from: second.id, caret: 0, forward: true)?.id == title.id)
        #expect(changes.step(from: title.id, caret: 0, forward: false)?.id == title.id)
        // With every run explained they are all there to step through.
        let all = shown(
            "# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n",
            accepted: [(("# Title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n") as NSString).range(of: ", edited")]
        )
        #expect(all.unreviewed == 0)
        #expect(all.step(from: nil, caret: 0, forward: true) != nil)
    }

    @Test func anAcceptedSuggestionSaysWhatToFindItBy() throws {
        func annotation(_ fields: String) throws -> Annotation {
            let json =
                #"{"version":1,"annotations":[{"id":"a","source":"agent","author":"claude","context_before":"The ","created":"2026-01-01T00:00:00Z","#
                + fields + "}]}"
            return try Sidecar.parse(json).annotations[0]
        }
        let accepted = #""resolved":true,"resolved_as":"accepted""#
        let replaced = try annotation(#""kind":"replace","target":"old","replacement":"new","# + accepted)
        #expect(replaced.acceptedEdit?.contextBefore == "The ")
        #expect(replaced.acceptedEdit?.text == "new")
        let taken = try annotation(#""kind":"delete","target":"old","# + accepted)
        #expect(taken.acceptedEdit != nil && taken.acceptedEdit?.text == nil)
        #expect(try annotation(#""kind":"replace","target":"old","replacement":"new","resolved":false"#).acceptedEdit == nil)
        #expect(
            try annotation(#""kind":"replace","target":"old","replacement":"new","resolved":true,"resolved_as":"rejected""#).acceptedEdit
                == nil
        )
        #expect(try annotation(#""kind":"comment","comment":"hm","# + accepted).acceptedEdit == nil)
    }

    @Test func theSourceGetsTheSameRunsWithoutAPreview() {
        let now = "# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let (shownRuns, _) = shown(now)
        let source = PreviewChanges(
            LineChanges(committed: committed, now: now, merging: false),
            committed: committed,
            markdown: now,
            preview: nil
        )
        // The same runs, with the same ids: what is open in one is open in the other.
        #expect(source.runs.map(\.id) == shownRuns.runs.map(\.id))
        #expect(source.runs.map(\.state) == shownRuns.runs.map(\.state))
        // Placed in the file itself: the heading with its marker, the paragraph without its line break.
        #expect(source.runs.map { (now as NSString).substring(with: $0.range) } == ["# New title", "Second paragraph, edited."])
        #expect(source.runs.map(\.lineRange) == [0..<1, 4..<5])
        // And as lines, for the gutter.
        #expect(source.lineChanges(lineCount: 6) == LineChanges(committed: committed, now: now))
    }

    @Test func aRunSaysWhatToWriteDownToMarkItReviewed() throws {
        let now = "# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n"
        let (changes, _) = shown(now)
        let mark = try #require(PreviewChanges.reviewMark(of: changes.runs[1], in: now))
        #expect(mark.target == "Second paragraph, edited.")
        #expect(mark.contextBefore.hasSuffix("First paragraph."))
        // Text taken out: only the words before the gap.
        let gone = "# Title\n\nSecond paragraph.\n"
        let taken = try #require(PreviewChanges.reviewMark(of: shown(gone).0.runs[0], in: gone))
        #expect(taken.target == nil && taken.contextBefore.hasSuffix("Title"))
    }

    @Test func nextAndPreviousGoRound() {
        let (changes, _) = shown("# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n")
        #expect(changes.runs.count == 2)
        let first = changes.runs[0]
        let second = changes.runs[1]
        #expect(changes.next(after: first.range.location) == second)
        #expect(changes.next(after: second.range.location) == first)
        #expect(changes.previous(before: first.range.location) == second)
        #expect(changes.previous(before: second.range.location) == first)
    }
}
