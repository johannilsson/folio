import FolioKit
import Foundation
import Testing

@Suite struct SourcePicturesTests {
    let text =
        "# Title\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nSome words.\n\n![A jar](img/jar.png)\n\nThe end.\n"

    @Test func aDiagramAndAnImageAreFound() throws {
        let found = SourcePictures.find(in: text)
        #expect(found.map(\.kind) == [.mermaid("flowchart LR\n  A --> B"), .image(path: "img/jar.png", alt: "A jar")])
        #expect(found.map(\.lines) == [2...5, 9...9])
        let diagram = try #require(found.first)
        #expect((text as NSString).substring(with: diagram.range) == "```mermaid\nflowchart LR\n  A --> B\n```\n")
    }

    @Test func theHintNamesWhatThePictureIs() {
        #expect(SourcePictures.find(in: text).map(\.label) == ["mermaid", "image"])
    }

    @Test func otherCodeIsNotAPictureAndHidesWhatIsInIt() {
        let text = "```swift\nlet a = 1\n![not](a.png)\n```\n\n~~~mermaid\nA --> B\n~~~\n"
        #expect(SourcePictures.find(in: text).map(\.kind) == [.mermaid("A --> B")])
    }

    @Test func aFenceThatIsNeverClosedIsNotABlock() {
        #expect(SourcePictures.find(in: "```mermaid\nA --> B\n").isEmpty)
        // A shorter fence of the same kind does not close a longer one.
        #expect(SourcePictures.find(in: "````mermaid\nA --> B\n```\n").isEmpty)
    }

    @Test func anImageInASentenceIsNotOne() {
        #expect(SourcePictures.find(in: "See ![a](a.png) here\n").isEmpty)
        #expect(SourcePictures.find(in: "![a](a.png \"A title\")  \n").map(\.kind) == [.image(path: "a.png", alt: "a")])
    }

    @Test func theCaretOpensABlockOnlyInsideIt() throws {
        let found = SourcePictures.find(in: text)
        let diagram = try #require(found.first)
        func opens(_ at: Int, _ length: Int = 0) -> Bool {
            SourcePictures.opens(diagram, selection: NSRange(location: at, length: length))
        }
        #expect(!opens(diagram.range.location - 1))
        #expect(opens(diagram.range.location))
        #expect(opens(diagram.range.upperBound - 1))
        // The start of the line after the block is not in it.
        #expect(!opens(diagram.range.upperBound))
    }

    @Test func aSelectionOpensWhatItTakesPartOf() throws {
        let diagram = try #require(SourcePictures.find(in: text).first)
        #expect(SourcePictures.opens(diagram, selection: NSRange(location: 0, length: diagram.range.location + 3)))
        #expect(!SourcePictures.opens(diagram, selection: NSRange(location: 0, length: diagram.range.location)))
    }

    @Test func theCaretAtTheEndOfTheTextIsInALastBlock() throws {
        let text = "![a](a.png)"
        let picture = try #require(SourcePictures.find(in: text).first)
        #expect(SourcePictures.opens(picture, selection: NSRange(location: text.utf16.count, length: 0)))
    }

    @Test func anImageIsFoundFromTheFolderOfTheFile() throws {
        let base = URL(fileURLWithPath: "/notes/wine", isDirectory: true)
        let image = try #require(SourcePictures.find(in: "![a](img/a%20b.png)\n").first)
        #expect(image.asset(base: base, plantUML: false)?.key == "image:file:///notes/wine/img/a%20b.png")
        #expect(image.asset(base: nil, plantUML: false) == nil)
        let web = try #require(SourcePictures.find(in: "![a](https://example.com/a.png)\n").first)
        #expect(web.asset(base: nil, plantUML: false)?.key == "image:https://example.com/a.png")
    }

    @Test func plantUMLNeedsSomethingToDrawIt() throws {
        let block = try #require(SourcePictures.find(in: "```plantuml\nA -> B\n```\n").first)
        #expect(block.asset(base: nil, plantUML: false) == nil)
        #expect(block.asset(base: nil, plantUML: true)?.key == "plantuml:A -> B")
    }

    @Test func aPictureIsItsOwnSizeUnlessTheTextIsNarrower() {
        let small = SourcePictures.Fit(
            image: CGSize(width: 200, height: 100),
            diagram: true,
            captioned: false,
            width: 600,
            zoom: 1
        )
        #expect(small.size == CGSize(width: 200, height: 100))
        #expect(small.slot == 132)
        let wide = SourcePictures.Fit(
            image: CGSize(width: 800, height: 400),
            diagram: false,
            captioned: true,
            width: 400,
            zoom: 1
        )
        #expect(wide.size == CGSize(width: 400, height: 200))
        #expect(wide.slot == 230)
        let zoomed = SourcePictures.Fit(
            image: CGSize(width: 200, height: 100),
            diagram: false,
            captioned: false,
            width: 600,
            zoom: 1.5
        )
        #expect(zoomed.size == CGSize(width: 300, height: 150))
    }

    @Test func theRoomHasAtLeastTheLineNumbersHeight() {
        let tiny = SourcePictures.Fit(
            image: CGSize(width: 20, height: 10),
            diagram: false,
            captioned: false,
            width: 600,
            zoom: 1
        )
        #expect(tiny.slot == SourcePictures.Fit.least)
    }
}
