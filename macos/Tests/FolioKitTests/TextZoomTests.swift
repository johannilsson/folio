import AppKit
import FolioKit
import Testing

@Suite @MainActor struct TextZoomTests {
    @Test func theKeysStepThroughTheLevels() {
        #expect(TextZoom.bigger(1) == 1.1)
        #expect(TextZoom.smaller(1) == 0.9)
        #expect(TextZoom.bigger(3) == nil)
        #expect(TextZoom.smaller(0.5) == nil)
    }

    @Test func aValueThatIsNotALevelIsReadAsTheNearest() {
        #expect(TextZoom.level(1.3) == 1.25)
        #expect(TextZoom.level(7) == 3)
        // Nothing kept yet (the defaults give 0): actual size.
        #expect(TextZoom.level(0) == 1)
        #expect(TextZoom.level(.nan) == 1)
    }

    @Test func aPinchStepsOncePerStepAndKeepsTheRest() {
        let (scale, left) = TextZoom.pinch(1, gathered: TextZoom.pinchStep * 2.5)
        #expect(scale == 1.25)
        #expect(abs(left - TextZoom.pinchStep * 0.5) < 0.0001)
        #expect(TextZoom.pinch(1, gathered: -TextZoom.pinchStep).scale == 0.9)
        let small = TextZoom.pinch(1, gathered: TextZoom.pinchStep / 2)
        #expect(small.scale == 1 && small.left == TextZoom.pinchStep / 2)
    }

    @Test func aPinchPastTheEndDropsTheRest() {
        let top = TextZoom.pinch(3, gathered: 1)
        let bottom = TextZoom.pinch(0.5, gathered: -1)
        #expect(top.scale == 3 && top.left == 0)
        #expect(bottom.scale == 0.5 && bottom.left == 0)
    }

    @Test func theMenuSaysThePercent() {
        #expect(TextZoom.percent(1.25) == "125%")
        #expect(TextZoom.percent(0.67) == "67%")
    }

    @Test func fontsAndSpacingScaleAndTheCharactersStay() {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 10
        style.headIndent = 22
        style.minimumLineHeight = 22
        style.tabStops = [NSTextTab(textAlignment: .left, location: 22)]
        let bold = NSFont.systemFont(ofSize: 15, weight: .bold)
        let text = NSMutableAttributedString(string: "Bold text", attributes: [.font: bold, .paragraphStyle: style])
        TextZoom.apply(2, to: text)
        #expect(text.string == "Bold text")
        let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == 30)
        #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        let scaled = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(scaled?.paragraphSpacing == 20)
        #expect(scaled?.headIndent == 44)
        #expect(scaled?.minimumLineHeight == 44)
        #expect(scaled?.tabStops.first?.location == 44)
    }

    @Test func atActualSizeNothingIsTouched() {
        let font = NSFont.systemFont(ofSize: 15)
        let text = NSMutableAttributedString(string: "x", attributes: [.font: font])
        TextZoom.apply(1, to: text)
        #expect(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont === font)
    }

    @Test func thePreviewIsBuiltAtTheZoom() {
        let markdown = "# Title\n\nSome text\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"
        let actual = PreviewBuilder.build(markdown, plantUML: false)
        let bigger = PreviewBuilder.build(markdown, plantUML: false, zoom: 1.5)
        #expect(actual.text.string == bigger.text.string)
        func size(_ built: PreviewText, _ of: String) -> CGFloat? {
            let at = (built.text.string as NSString).range(of: of).location
            return (built.text.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize
        }
        #expect(size(bigger, "Some") == size(actual, "Some").map { $0 * 1.5 })
        #expect(size(bigger, "Title") == size(actual, "Title").map { $0 * 1.5 })
        #expect(bigger.tables.first?.natural == actual.tables.first.map { $0.natural * 1.5 })
    }

    @Test func theSourceIsStyledAtTheZoom() {
        let storage = NSTextStorage(string: "Some `code`\n")
        MarkdownHighlighter.apply(to: storage, zoom: 2)
        let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == MarkdownHighlighter.regular.pointSize * 2)
        // Styled again, it is not scaled twice.
        MarkdownHighlighter.apply(to: storage, zoom: 2)
        #expect(
            (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == MarkdownHighlighter.regular
                .pointSize * 2
        )
    }
}
