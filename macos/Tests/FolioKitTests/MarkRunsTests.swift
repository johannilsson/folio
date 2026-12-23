import FolioKit
import Foundation
import Testing

@Suite struct MarkRunsTests {
    func run(_ location: Int, _ length: Int, _ look: String) -> MarkRuns.Run<String> {
        MarkRuns.Run(range: NSRange(location: location, length: length), look: look)
    }

    @Test func nothingChangedDrawsNothing() {
        let runs = [run(0, 5, "purple"), run(10, 4, "red")]
        #expect(MarkRuns.changed(from: runs, to: runs).isEmpty)
    }

    @Test func aRunThatLooksDifferentIsDrawnAgainAlone() {
        let old = [run(0, 5, "purple"), run(10, 4, "red")]
        let new = [run(0, 5, "purple"), run(10, 4, "deeper red")]
        #expect(MarkRuns.changed(from: old, to: new) == [NSRange(location: 10, length: 4)])
    }

    @Test func aRunThatCameOrWentIsDrawnAgain() {
        let runs = [run(0, 5, "purple")]
        #expect(MarkRuns.changed(from: runs, to: runs + [run(20, 3, "red")]) == [NSRange(location: 20, length: 3)])
        #expect(MarkRuns.changed(from: runs + [run(20, 3, "red")], to: runs) == [NSRange(location: 20, length: 3)])
    }

    @Test func aRunThatGrewIsDrawnAgainOverBoth() {
        // A new mark painting across its words.
        #expect(
            MarkRuns.changed(from: [run(10, 2, "purple")], to: [run(10, 6, "purple")]) == [
                NSRange(location: 10, length: 6)
            ]
        )
    }

    @Test func rangesThatOverlapOrTouchAreJoinedAndTheRestKeptInOrder() {
        let old = [run(30, 4, "a"), run(0, 4, "a"), run(4, 3, "a")]
        let new = [run(30, 4, "b"), run(0, 4, "b"), run(4, 3, "b")]
        #expect(
            MarkRuns.changed(from: old, to: new) == [NSRange(location: 0, length: 7), NSRange(location: 30, length: 4)]
        )
    }

    @Test func runsInAnotherOrderDrawEverythingAgain() {
        // Where two marks overlap, the one drawn last is on top.
        let old = [run(0, 6, "purple"), run(4, 6, "red"), run(20, 2, "purple")]
        let new = [run(4, 6, "red"), run(0, 6, "purple"), run(20, 2, "purple")]
        #expect(
            MarkRuns.changed(from: old, to: new) == [
                NSRange(location: 0, length: 10), NSRange(location: 20, length: 2),
            ]
        )
    }

    @Test func oneOfTwoSameRunsGoingIsDrawnAgain() {
        let old = [run(0, 5, "purple"), run(0, 5, "purple")]
        #expect(MarkRuns.changed(from: old, to: [run(0, 5, "purple")]) == [NSRange(location: 0, length: 5)])
    }

    @Test func emptyRunsDrawNothing() {
        #expect(MarkRuns.changed(from: [run(3, 0, "purple")], to: []).isEmpty)
    }
}
