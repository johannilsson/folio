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

    /// A review with the runs `ids` open.
    private func opened(_ ids: Int...) -> ChangeReview {
        var review = ChangeReview()
        for id in ids { review.toggle(id) }
        return review
    }

    @Test func togglingOpensOrClosesOneRun() {
        var review = ChangeReview()
        #expect(review.open.isEmpty)
        review.toggle(1)
        #expect(review.open == [1])
        review.toggle(0)
        #expect(review.open == [0, 1])
        review.toggle(1)
        #expect(review.open == [0])
    }

    @Test func openingOneRunClosesTheOthers() {
        var review = opened(0, 1)
        review.openOnly(1)
        #expect(review.open == [1])
        review.closeAll()
        #expect(review.open.isEmpty)
    }

    @Test func showingAllOpensEveryRunOrClosesThemWhenAllAreOpen() {
        let runs = changes()
        var review = opened(1)
        #expect(!review.isShowingAll(runs))
        review.toggleAll(runs)
        #expect(review.open == [0, 1])
        #expect(review.isShowingAll(runs))
        review.toggleAll(runs)
        #expect(review.open.isEmpty)
        // With no runs nothing is shown, so the menu offers to show them.
        #expect(!review.isShowingAll(.empty))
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
        #expect(opened(0).step(runs, caret: 0, forward: true)?.id == 1)
        #expect(opened(1).step(runs, caret: 0, forward: true)?.id == 0)
        #expect(opened(0, 1).step(runs, caret: 0, forward: false)?.id == 1)
        // With none open, from the caret.
        #expect(opened().step(runs, caret: 10, forward: true)?.id == 1)
        #expect(opened().step(.empty, caret: 0, forward: true) == nil)
    }

    @Test func afterKeepingTheNextUnexplainedRunOpens() {
        #expect(ChangeReview.nextUnreviewed(changes(), after: 0)?.id == 1)
        // The kept one is passed over once it is explained.
        #expect(ChangeReview.nextUnreviewed(changes(firstState: .reviewed), after: 20)?.id == 1)
        // With every run explained none is left to open.
        #expect(ChangeReview.nextUnreviewed(changes(secondState: .reviewed, firstState: .reviewed), after: 0) == nil)
    }
}
