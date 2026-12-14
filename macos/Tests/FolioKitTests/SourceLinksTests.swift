import Foundation
import FolioKit
import Testing

@Suite struct SourceLinksTests {
    /// The link at the first character of `marked` in `text`.
    func link(_ text: String, at marked: String) -> String? {
        let index = (text as NSString).range(of: marked).location
        return SourceLinks.link(at: index, in: text)?.absoluteString
    }

    @Test func aMarkdownLinkFromItsTextOrItsTarget() {
        let text = "See [the plan](plan.md#steps) first."
        #expect(link(text, at: "the plan") == "plan.md#steps")
        #expect(link(text, at: "plan.md") == "plan.md#steps")
        #expect(link(text, at: "[") == "plan.md#steps")
        #expect(link(text, at: ")") == "plan.md#steps")
    }

    @Test func outsideALinkThereIsNone() {
        let text = "See [the plan](plan.md) first."
        #expect(link(text, at: "See") == nil)
        #expect(link(text, at: " first") == nil)
        #expect(SourceLinks.link(at: 99, in: text) == nil)
    }

    @Test func anImageATitleAndAngleBrackets() {
        #expect(link("![chart](img/chart.png)", at: "chart") == "img/chart.png")
        #expect(link("[a](b.md \"The title\")", at: "a") == "b.md")
        #expect(link("[a](<my notes.md>)", at: "a") == "my%20notes.md")
    }

    @Test func aWebAddressBareOrInAngles() {
        #expect(link("Go to https://example.com/a.", at: "example") == "https://example.com/a")
        #expect(link("<https://example.com>", at: "example") == "https://example.com")
        #expect(link("[site](https://example.com)", at: "site") == "https://example.com")
    }

    @Test func aWikiLink() {
        let text = "Read [[requirements#R4|the requirements]] now."
        #expect(link(text, at: "the requirements") == WikiLink(name: "requirements", heading: "R4").url.absoluteString)
    }

    @Test func theLinkOnItsOwnLine() {
        // The second line's link, in UTF-16 past an emoji.
        let text = "😀 [one](one.md)\n[two](two.md)"
        #expect(link(text, at: "two") == "two.md")
        #expect(link(text, at: "one") == "one.md")
    }
}
