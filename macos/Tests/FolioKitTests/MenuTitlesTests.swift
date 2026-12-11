import FolioKit
import Testing

@Suite struct MenuTitlesTests {
    @Test func aPaneItemSaysWhatChoosingItDoes() {
        #expect(MenuTitles.pane("Comments", shown: false) == "Show Comments")
        #expect(MenuTitles.pane("Comments", shown: true) == "Hide Comments")
    }

    @Test func theModeItemNamesTheOtherMode() {
        #expect(MenuTitles.mode(sourceOn: false) == "Show Markdown Source")
        #expect(MenuTitles.mode(sourceOn: true) == "Show Preview")
    }
}
