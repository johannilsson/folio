import CoreGraphics
import FolioKit
import Testing

@Suite struct TableScrollTests {
    @Test func aTableScrollsNoFurtherThanItsWidestLine() {
        #expect(TableScroll.clamped(50, natural: 800, visible: 500) == 50)
        #expect(TableScroll.clamped(400, natural: 800, visible: 500) == 300)
        #expect(TableScroll.clamped(-20, natural: 800, visible: 500) == 0)
    }

    @Test func aTableThatFitsDoesNotScroll() {
        #expect(TableScroll.clamped(100, natural: 400, visible: 500) == 0)
        #expect(TableScroll.thumb(offset: 0, natural: 400, visible: 500) == nil)
    }

    @Test func theCaretPastTheRightEdgeScrollsItIntoView() {
        // At 600 with 500 visible: scrolled just enough to leave the margin after it.
        #expect(TableScroll.revealing(600, from: 0, natural: 800, visible: 500) == 124)
    }

    @Test func theCaretPastTheLeftEdgeScrollsBack() {
        #expect(TableScroll.revealing(100, from: 300, natural: 800, visible: 500) == 76)
        #expect(TableScroll.revealing(10, from: 300, natural: 800, visible: 500) == 0)
    }

    @Test func theCaretInViewLeavesItWhereItIs() {
        #expect(TableScroll.revealing(300, from: 100, natural: 800, visible: 500) == 100)
    }

    @Test func theThumbShowsWhatPartIsInView() {
        let thumb = TableScroll.thumb(offset: 300, natural: 800, visible: 400)
        #expect(thumb?.start == 0.375)
        #expect(thumb?.width == 0.5)
    }
}
