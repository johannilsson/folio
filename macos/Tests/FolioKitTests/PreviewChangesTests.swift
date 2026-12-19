import Foundation
import FolioKit
import Testing

@Suite struct PreviewChangesTests {
    let committed = "# Title\n\nFirst paragraph.\n\nSecond paragraph.\n"

    private func shown(_ now: String) -> (PreviewChanges, NSString) {
        let preview = PreviewBuilder.build(now, plantUML: false)
        let changes = PreviewChanges(LineChanges(committed: committed, now: now), committed: committed, markdown: now, preview: preview)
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
        #expect(shown("# Title\n\nFirst paragraph.\n\nNew one.\n\nAnd another.\n\nSecond paragraph.\n").0.runs[0].summary == "2 lines added")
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

    @Test func nextAndPreviousGoRound() {
        let (changes, _) = shown("# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n")
        #expect(changes.runs.count == 2)
        let first = changes.runs[0], second = changes.runs[1]
        #expect(changes.next(after: first.range.location) == second)
        #expect(changes.next(after: second.range.location) == first)
        #expect(changes.previous(before: first.range.location) == second)
        #expect(changes.previous(before: second.range.location) == first)
    }
}
