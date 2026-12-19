import Foundation
import FolioKit
import Testing

@Suite struct SourceDiffTests {
    /// The diff of the line `line` (from 0) of `now` against `was`, the committed text of that line.
    private func diff(_ was: String, _ now: String, line: Int = 0) -> SourceDiff {
        let lines = now.split(separator: "\n", omittingEmptySubsequences: false)
        let start = lines[..<line].reduce(0) { $0 + $1.utf16.count + 1 }
        return SourceDiff(committed: was + "\n", now: lines[line] + "\n", at: start, in: now)
    }

    @Test func wordsTakenOutOfALineAreShownInTheLine() {
        let now = "Open **Settings → Developers**.\n"
        let result = diff("Open **Settings → API access**.", now)
        #expect(result.inline == [.init(at: 18, text: "API access")])
        #expect(result.whole.isEmpty)
        #expect(result.added.map { (now as NSString).substring(with: $0) } == ["Developers"])
    }

    @Test func wordsPutInAreUnderlinedWithoutTheLineBreak() {
        let now = "one two three\n"
        let result = diff("one three", now)
        #expect(result.added.map { (now as NSString).substring(with: $0) } == ["two"])
        #expect(result.inline.isEmpty)
    }

    @Test func aWholeLineTakenOutIsShownAboveTheLineAfterIt() {
        // HEAD had "Gone line." between "First." and "Last."; the file has "First.\nLast.\n".
        let now = "First.\nLast.\n"
        let result = SourceDiff(committed: "Gone line.\n", now: "", at: 7, in: now)
        #expect(result.inline.isEmpty)
        #expect(result.whole == [.init(line: 1, lines: ["Gone line."])])
        #expect(result.added.isEmpty)
    }

    @Test func aLineReplacedByAnotherIsShownAboveItAndItsWordsAreNew() {
        let now = "First.\nBrand new sentence.\n"
        let result = SourceDiff(committed: "Old sentence entirely.\n", now: "Brand new sentence.\n", at: 7, in: now)
        #expect(result.inline.isEmpty)
        #expect(result.whole == [.init(line: 1, lines: ["Old sentence entirely."])])
        #expect(!result.added.isEmpty)
    }

    @Test func wordsTakenOutAtTheStartOfALineHaveNoCharacterBeforeThemToStandAfter() {
        // They would have to go before the line's first word: shown above, as lines.
        let now = "bar baz\n"
        let result = diff("foo bar baz", now)
        #expect(result.inline.isEmpty)
        #expect(result.whole == [.init(line: 0, lines: ["foo bar baz"])])
    }

    @Test func blankSpaceTakenOutIsNothingToShow() {
        let result = diff("one  two", "one two\n")
        #expect(result.inline.isEmpty && result.whole.isEmpty)
    }
}
