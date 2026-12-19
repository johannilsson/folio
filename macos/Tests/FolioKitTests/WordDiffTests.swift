import Foundation
import FolioKit
import Testing

@Suite struct WordDiffTests {
    private func added(_ diff: WordDiff, in now: String) -> [String] {
        diff.added.map { (now as NSString).substring(with: $0) }
    }

    @Test func noDifferenceIsNothing() {
        let diff = WordDiff(committed: "Same words.\n", now: "Same words.\n")
        #expect(diff.removed.isEmpty && diff.added.isEmpty)
    }

    @Test func aReplacedWordIsRemovedBeforeTheNewOne() {
        let now = "The slow fox.\n"
        let diff = WordDiff(committed: "The quick fox.\n", now: now)
        #expect(diff.removed == [.init(text: "quick", at: 4)])
        #expect(added(diff, in: now) == ["slow"])
    }

    @Test func wordsTakenOutKeepWhereTheyWere() {
        let diff = WordDiff(committed: "One two three.\n", now: "One three.\n")
        #expect(diff.removed == [.init(text: "two ", at: 4)])
        #expect(diff.added.isEmpty)
    }

    @Test func wordsPutInAreOneRangeWithTheirNeighbours() {
        let now = "One new extra three.\n"
        let diff = WordDiff(committed: "One three.\n", now: now)
        #expect(diff.removed.isEmpty)
        #expect(added(diff, in: now) == ["new extra "])
    }

    @Test func aWholeParagraphTakenOutIsRemovedAtTheEnd() {
        let diff = WordDiff(committed: "Gone sentence.\n", now: "")
        #expect(diff.removed == [.init(text: "Gone sentence.\n", at: 0)])
    }

    @Test func aWholeParagraphPutInIsAllAdded() {
        let now = "Brand new.\n"
        let diff = WordDiff(committed: "", now: now)
        #expect(added(diff, in: now) == ["Brand new.\n"])
    }

    @Test func offsetsCountUTF16() {
        let now = "😀 slow fox\n"
        let diff = WordDiff(committed: "😀 quick fox\n", now: now)
        #expect(diff.removed == [.init(text: "quick", at: 3)])
        #expect(added(diff, in: now) == ["slow"])
    }

    @Test func shownLeavesOutMarkersAndBlankLines() {
        #expect(WordDiff.shown("## A **bold** title\n\n- item\n") == "A bold title\nitem\n")
        #expect(WordDiff.shown("some `code` here") == "some code here")
    }
}
