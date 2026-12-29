import AppKit
import FolioKit
import Testing

@Suite @MainActor struct MarkdownHighlighterTests {
    let source = "# Title\n\nSome `code` and **bold**\n\n```\nlet x\n```\n"

    func highlighted() -> NSTextStorage {
        let storage = NSTextStorage(string: source)
        MarkdownHighlighter.apply(to: storage)
        return storage
    }

    func at(_ text: String, _ storage: NSTextStorage) -> Int {
        (storage.string as NSString).range(of: text).location
    }

    @Test func leavesTheCharactersAlone() {
        #expect(highlighted().string == source)
    }

    @Test func aHeadingIsHeavierThanTheText() {
        let storage = highlighted()
        let heading = storage.attribute(.font, at: at("Title", storage), effectiveRange: nil) as? NSFont
        let text = storage.attribute(.font, at: at("Some", storage), effectiveRange: nil) as? NSFont
        #expect(text == MarkdownHighlighter.regular)
        #expect(heading != nil && heading != MarkdownHighlighter.regular)
    }

    @Test func inlineCodeAndBoldAreMarked() {
        let storage = highlighted()
        #expect(storage.attribute(.backgroundColor, at: at("`code`", storage), effectiveRange: nil) != nil)
        #expect(storage.attribute(.backgroundColor, at: at("Some", storage), effectiveRange: nil) == nil)
        let bold = storage.attribute(.font, at: at("**bold**", storage), effectiveRange: nil) as? NSFont
        #expect(bold != MarkdownHighlighter.regular)
    }

    @Test func codeInAFenceIsColouredAndNotReadAsMarkdown() {
        let storage = highlighted()
        let code = storage.attribute(.foregroundColor, at: at("let x", storage), effectiveRange: nil) as? NSColor
        #expect(code != nil && code != NSColor.labelColor)
    }

    @Test func aWikiLinkIsColouredAsALink() {
        let storage = NSTextStorage(string: "See [[requirements#R4|them]] and [a](a.md).")
        MarkdownHighlighter.apply(to: storage)
        func colour(_ text: String) -> NSColor? {
            storage.attribute(.foregroundColor, at: at(text, storage), effectiveRange: nil) as? NSColor
        }
        #expect(colour("[[") == colour("[a]"))
        #expect(colour("them]]") == colour("[a]"))
        #expect(colour("See") == NSColor.labelColor)
    }

    @Test func aBareAddressIsColouredAsALinkWithoutTheFullStop() {
        let storage = NSTextStorage(string: "Go to https://example.com/a. And [a](a.md).")
        MarkdownHighlighter.apply(to: storage)
        func colour(_ text: String) -> NSColor? {
            storage.attribute(.foregroundColor, at: at(text, storage), effectiveRange: nil) as? NSColor
        }
        #expect(colour("https") == colour("[a]"))
        #expect(colour("/a.") == colour("[a]"))
        #expect(colour(". And") == NSColor.labelColor)
    }

    @Test func theTextIsProportionalAndCodeIsMonospaced() {
        let storage = highlighted()
        func font(_ text: String) -> NSFont? {
            storage.attribute(.font, at: at(text, storage), effectiveRange: nil) as? NSFont
        }
        #expect(font("Some")?.isFixedPitch == false)
        #expect(font("`code`") == MarkdownHighlighter.mono)
        #expect(font("let x") == MarkdownHighlighter.mono)
    }

    let tables = "A | B\n|---|:--|\n| a | **b** |\n\nAfter | it\n"

    @Test func aTableIsMonospacedAndItsLinesAreNotWrapped() {
        let storage = NSTextStorage(string: tables)
        MarkdownHighlighter.apply(to: storage)
        for row in ["A | B", "|---", "| a", "**b**"] {
            #expect(
                storage.attribute(.font, at: at(row, storage), effectiveRange: nil) as? NSFont
                    == MarkdownHighlighter.mono
            )
            let style =
                storage.attribute(.paragraphStyle, at: at(row, storage), effectiveRange: nil) as? NSParagraphStyle
            #expect(style?.lineBreakMode == .byClipping)
        }
        // A blank line ends it; a line with a bar and no `---|` row under it is text.
        #expect(
            storage.attribute(.font, at: at("After", storage), effectiveRange: nil) as? NSFont
                == MarkdownHighlighter.regular
        )
    }

    @Test func tablesAreFoundRowToRowAndNotInAFence() {
        let text = "Text\nA | B\n---|---\n1 | 2\n\n```\nC | D\n---|---\n```\n"
        let found = MarkdownHighlighter.tables(in: text)
        #expect(found.map { (text as NSString).substring(with: $0) } == ["A | B\n---|---\n1 | 2"])
    }

    /// Fences that do not close the block they are in: of the other character, shorter, or with text after them.
    @Test(arguments: ["```\n~~~\ncode\n```\n", "````\n```\ncode\n````\n", "```\none\n```js\ncode\n```\n"])
    func theTextAfterABlockWithAFenceInItIsNotCode(block: String) {
        let text = block + "\nAfter\n\nA | B\n---|---\n"
        let storage = NSTextStorage(string: text)
        MarkdownHighlighter.apply(to: storage)
        func font(_ text: String) -> NSFont? {
            storage.attribute(.font, at: at(text, storage), effectiveRange: nil) as? NSFont
        }
        #expect(font("code") == MarkdownHighlighter.mono)
        #expect(font("After") == MarkdownHighlighter.regular)
        let found = MarkdownHighlighter.tables(in: text)
        #expect(found.map { (text as NSString).substring(with: $0) } == ["A | B\n---|---"])
    }

    @Test func aLongTableLineStaysOneLine() {
        let storage = NSTextStorage(
            string: "| a | b |\n|---|---|\n| " + String(repeating: "wide cell ", count: 40) + "| x |\nText "
                + String(repeating: "that wraps ", count: 40)
        )
        MarkdownHighlighter.apply(to: storage)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        func lineCount(_ text: String) -> Int {
            let line = (storage.string as NSString).lineRange(for: NSRange(location: at(text, storage), length: 0))
            var count = 0
            let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in count += 1 }
            return count
        }
        #expect(lineCount("| wide") == 1)
        #expect(lineCount("Text") > 1)
    }

    /// Records the part of a text storage that each edit touches.
    private final class Edits: NSObject, NSTextStorageDelegate {
        var ranges: [NSRange] = []

        func textStorage(
            _ textStorage: NSTextStorage,
            didProcessEditing editedMask: NSTextStorageEditActions,
            range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            ranges.append(editedRange)
        }
    }

    /// With characters the font does not have, before and after the edit: AppKit gives those another font.
    let arrows = "First ↩ line\n\nSome text here\n\n## Heading ⋮\n\nLast `code` ↩ line\n"

    @Test(arguments: [1, 1.5]) func stylingAgainTouchesNothing(zoom: CGFloat) {
        let storage = NSTextStorage(string: arrows)
        MarkdownHighlighter.apply(to: storage, zoom: zoom)
        let edits = Edits()
        storage.delegate = edits
        MarkdownHighlighter.apply(to: storage, zoom: zoom)
        #expect(edits.ranges.allSatisfy { $0.length == 0 })
    }

    @Test func stylingAgainTakesAwayALookPutOnTheText() {
        // The space the editor leaves for removed words, which it puts back after each restyle.
        let storage = highlighted()
        storage.addAttribute(.kern, value: 9, range: NSRange(location: at("Some", storage), length: 1))
        MarkdownHighlighter.apply(to: storage)
        #expect(storage.isEqual(to: highlighted()))
    }

    @Test func anEditIsStyledWithoutTouchingTheOtherLines() {
        let storage = NSTextStorage(string: arrows)
        MarkdownHighlighter.apply(to: storage)
        storage.replaceCharacters(in: NSRange(location: at("text", storage), length: 4), with: "**bold**")
        let edits = Edits()
        storage.delegate = edits
        MarkdownHighlighter.apply(to: storage)
        let line = (storage.string as NSString).lineRange(for: NSRange(location: at("**bold**", storage), length: 0))
        let touched = edits.ranges.filter { $0.length > 0 }
        #expect(!touched.isEmpty)
        #expect(touched.allSatisfy { NSIntersectionRange($0, line) == $0 })
    }

    @Test(arguments: [1, 1.5]) func anEditedTextLooksLikeOneOpenedAnew(zoom: CGFloat) {
        let storage = NSTextStorage(string: arrows)
        MarkdownHighlighter.apply(to: storage, zoom: zoom)
        // A fence that opens changes the look of all that follows it, and one that goes changes it back.
        for (old, new) in [("Some text", "```\nSome text"), ("Heading", "# Heading ↩"), ("```\n", "> ")] {
            storage.replaceCharacters(in: (storage.string as NSString).range(of: old), with: new)
            MarkdownHighlighter.apply(to: storage, zoom: zoom)
            let anew = NSTextStorage(string: storage.string)
            MarkdownHighlighter.apply(to: anew, zoom: zoom)
            #expect(storage.isEqual(to: anew))
        }
    }

    @Test func everyLineHasTheEditorsLineHeight() {
        let storage = highlighted()
        let style =
            storage.attribute(.paragraphStyle, at: at("Some", storage), effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.minimumLineHeight == MarkdownHighlighter.paragraph.minimumLineHeight)
    }
}
