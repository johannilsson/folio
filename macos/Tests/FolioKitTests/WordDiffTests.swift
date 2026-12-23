import FolioKit
import Foundation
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

    @Test func aRewrittenSentenceIsOneEditNotAScatterOfSharedWords() {
        // Two unrelated texts that share "Tokens", "expire", "after" and "Refresh them".
        let old =
            "Tokens expire after one hour. Refresh them when a request returns 401. Old tokens can be reused for five minutes after a refresh.\n"
        let now =
            "4. Store it in your secrets manager, never in the repository.\n\nTokens expire after 15 minutes. Refresh them with `POST /auth/refresh` before they run out.\n"
        let diff = WordDiff(committed: old, now: now)
        #expect(diff.removed.count <= 2, "\(diff.removed)")
        #expect(diff.added.count <= 2, "\(diff.added.map { (now as NSString).substring(with: $0) })")
    }

    @Test func aSmallEditInALongSentenceKeepsTheWordsAroundIt() {
        let now = "The quick brown fox jumps over the sleepy dog near the river.\n"
        let diff = WordDiff(committed: "The quick brown fox jumps over the lazy dog near the river.\n", now: now)
        #expect(diff.removed == [.init(text: "lazy", at: 35)])
        #expect(diff.added.map { (now as NSString).substring(with: $0) } == ["sleepy"])
    }

    @Test func aLineBreakBetweenTwoEditsKeepsThemOnTheirOwnLines() {
        // Both lines are rewritten and share only the line break and a full stop: still two edits, one per line.
        let now = "Alpha beta gamma delta epsilon.\nOne two three four five.\n"
        let diff = WordDiff(committed: "Zeta eta theta iota kappa.\nSix seven eight nine ten.\n", now: now)
        #expect(diff.removed.count == 2)
        #expect(!diff.removed.contains { $0.text.contains("\n") })
    }

    @Test func aShortWordAlikeBetweenTwoLargeEditsIsPartOfThem() {
        // "the" alone between two rewritten halves is not a landmark.
        let diff = WordDiff(
            committed: "alpha beta gamma the delta epsilon zeta\n",
            now: "one two three the four five six\n"
        )
        #expect(diff.removed.count == 1 && diff.added.count == 1)
    }

    @Test func wordsAreCutAtLineBreaksAndTrimmed() {
        let text = "one two\n\nthree four\n"
        // From the space before "two" to the end of "three".
        let ranges = WordDiff.words(in: [NSRange(location: 3, length: 11)], of: text)
        #expect(ranges.map { (text as NSString).substring(with: $0) } == ["two", "three"])
        #expect(WordDiff.words(in: [NSRange(location: 7, length: 2)], of: text).isEmpty)
    }

    @Test func shownLeavesOutMarkersAndBlankLines() {
        #expect(WordDiff.shown("## A **bold** title\n\n- item\n") == "A bold title\nitem\n")
        #expect(WordDiff.shown("some `code` here") == "some code here")
    }
}
