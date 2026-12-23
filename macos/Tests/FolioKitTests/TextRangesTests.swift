import AppKit
import FolioKit
import Testing

@Suite struct TextRangesTests {
    let text = "a  two words \n" as NSString

    @Test func aRangeLosesTheBlanksAtItsEnds() {
        #expect(text.trimmingBlanks(NSRange(location: 1, length: 12)) == NSRange(location: 3, length: 9))
        #expect(text.trimmingBlanks(NSRange(location: 3, length: 9)) == NSRange(location: 3, length: 9))
    }

    @Test func aRangeOfOnlyBlanksIsEmpty() {
        #expect(text.trimmingBlanks(NSRange(location: 1, length: 2)).length == 0)
    }

    @Test func aRangeTakesTheBlanksOnEitherSide() {
        #expect(text.includingBlanks(around: NSRange(location: 3, length: 9)) == NSRange(location: 1, length: 13))
        // As far as the text goes, and no further.
        #expect(text.includingBlanks(around: text.fullRange) == text.fullRange)
    }

    @Test func halfOfAnEmojiIsNotBlank() {
        #expect(!("🍷" as NSString).isBlank(at: 0))
    }

    @Test func aChangedStyleLeavesTheOneItCameFrom() {
        let style = NSParagraphStyle().with { $0.headIndent = 12 }
        let wider = style.with { $0.headIndent += 8 }
        #expect(style.headIndent == 12)
        #expect(wider.headIndent == 20)
    }
}
