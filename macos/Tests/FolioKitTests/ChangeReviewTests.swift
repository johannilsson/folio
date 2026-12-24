import FolioKit
import Foundation
import Testing

@Suite struct ChangeReviewTests {
    /// Two runs, placed differently when displayed (`range`) and in the file (`source`).
    private func changes(secondState: ChangeState = .unreviewed, firstState: ChangeState = .unreviewed)
        -> PreviewChanges
    {
        PreviewChanges(runs: [
            .init(
                range: NSRange(location: 0, length: 5),
                kind: .changed,
                id: 0,
                source: NSRange(location: 10, length: 10),
                state: firstState
            ),
            .init(
                range: NSRange(location: 20, length: 5),
                kind: .changed,
                id: 1,
                source: NSRange(location: 40, length: 10),
                state: secondState
            ),
        ])
    }

    @Test func togglingOpensOrClosesOneRun() {
        #expect(ChangeReview.toggled([], 1) == [1])
        #expect(ChangeReview.toggled([0, 1], 1) == [0])
        #expect(ChangeReview.toggled([0], 1) == [0, 1])
    }

    @Test func showingAllOpensEveryRunOrClosesThemWhenAllAreOpen() {
        #expect(ChangeReview.showingAll([], of: [0, 1]) == [0, 1])
        #expect(ChangeReview.showingAll([1], of: [0, 1]) == [0, 1])
        #expect(ChangeReview.showingAll([0, 1], of: [0, 1]).isEmpty)
        #expect(ChangeReview.isShowingAll([0, 1], of: [0, 1]))
        #expect(!ChangeReview.isShowingAll([1], of: [0, 1]))
        // With no runs nothing is shown, so the menu offers to show them.
        #expect(!ChangeReview.isShowingAll([], of: []))
    }

    @Test func theRunAtTheCaretIsPlacedByTheViewsOwnRange() {
        let runs = changes()
        // Displayed: the caret at 22 is in the second run; in the file it is before the first.
        #expect(ChangeReview.atCaret(22, in: runs, place: \.range)?.id == 1)
        #expect(ChangeReview.atCaret(15, in: runs, place: \.source)?.id == 0)
        #expect(ChangeReview.atCaret(45, in: runs, place: \.source)?.id == 1)
        // Just after a run's end is still that run.
        #expect(ChangeReview.atCaret(5, in: runs, place: \.range)?.id == 0)
        // Between runs: the next one after the caret.
        #expect(ChangeReview.atCaret(10, in: runs, place: \.range)?.id == 1)
        #expect(ChangeReview.atCaret(0, in: .empty, place: \.range) == nil)
    }

    @Test func steppingGoesOnFromTheOpenRuns() {
        let runs = changes()
        #expect(ChangeReview.step(runs, open: [0], caret: 0, forward: true)?.id == 1)
        #expect(ChangeReview.step(runs, open: [1], caret: 0, forward: true)?.id == 0)
        #expect(ChangeReview.step(runs, open: [0, 1], caret: 0, forward: false)?.id == 1)
        // With none open, from the caret.
        #expect(ChangeReview.step(runs, open: [], caret: 10, forward: true)?.id == 1)
        #expect(ChangeReview.step(.empty, open: [], caret: 0, forward: true) == nil)
    }

    @Test func afterKeepingTheNextUnexplainedRunOpens() {
        #expect(ChangeReview.nextUnreviewed(changes(), after: 0)?.id == 1)
        // The kept one is passed over once it is explained.
        #expect(ChangeReview.nextUnreviewed(changes(firstState: .reviewed), after: 20)?.id == 1)
        // With every run explained none is left to open.
        #expect(ChangeReview.nextUnreviewed(changes(secondState: .reviewed, firstState: .reviewed), after: 0) == nil)
    }
}
