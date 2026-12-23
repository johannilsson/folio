import FolioKit
import Foundation
import Testing

@Suite struct PlantUMLSettingsTests {
    // MARK: reading the defaults

    @Test func withoutAModeACommandWinsOverAServer() {
        #expect(PlantUMLSettings(mode: nil, command: "plantuml", server: "https://p.example").mode == .command)
        #expect(PlantUMLSettings(mode: nil, command: " ", server: "https://p.example").mode == .server)
        #expect(PlantUMLSettings(mode: nil, command: nil, server: nil).mode == .off)
    }

    @Test func aModeIsKeptWhateverIsSet() {
        #expect(PlantUMLSettings(mode: "off", command: "plantuml", server: nil).renderer == nil)
        #expect(
            PlantUMLSettings(mode: "server", command: "plantuml", server: "https://p.example").renderer
                == .server("https://p.example")
        )
    }

    @Test func anUnknownModeIsReadAsIfThereWereNone() {
        #expect(PlantUMLSettings(mode: "later", command: "plantuml", server: nil).mode == .command)
    }

    // MARK: what draws

    @Test func aCommandIsSplitIntoWords() {
        #expect(
            PlantUMLSettings(mode: .command, command: " java  -jar /opt/plantuml.jar ").renderer
                == .command(["java", "-jar", "/opt/plantuml.jar"])
        )
    }

    @Test func anEmptyCommandIsHomebrewsPlantUML() {
        #expect(PlantUMLSettings(mode: .command).renderer == .command(["plantuml"]))
    }

    @Test func aServerLosesItsSpacesAndTrailingSlash() {
        #expect(
            PlantUMLSettings(mode: .server, server: " https://p.example/plantuml/ \n").renderer
                == .server("https://p.example/plantuml")
        )
    }

    @Test func anEmptyServerDrawsNothing() {
        #expect(PlantUMLSettings(mode: .server, server: "  ").renderer == nil)
    }

    // MARK: finding the command

    @Test func homebrewsFoldersComeBeforeThePath() {
        #expect(
            PlantUMLSettings.searchPath("/usr/bin:/bin") == ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        )
    }

    @Test func aProgramIsFoundInTheFirstFolderThatHasIt() {
        let found = PlantUMLSettings.locate("plantuml", in: ["/a", "/b", "/c"]) {
            $0 == "/b/plantuml" || $0 == "/c/plantuml"
        }
        #expect(found == "/b/plantuml")
        #expect(PlantUMLSettings.locate("plantuml", in: ["/a"]) { _ in false } == nil)
    }

    @Test func aPathIsLookedAtItself() {
        #expect(
            PlantUMLSettings.locate("/opt/pu/plantuml", in: ["/a"]) { $0 == "/opt/pu/plantuml" } == "/opt/pu/plantuml"
        )
        #expect(PlantUMLSettings.locate("/opt/pu/plantuml", in: ["/opt/pu"]) { $0 == "/a/plantuml" } == nil)
    }

    // MARK: the hint

    @Test func theHintSaysWhereACommandWasFoundOrHowToGetIt() {
        let settings = PlantUMLSettings(mode: .command)
        #expect(
            settings.hint(path: "/usr/bin") { $0 == "/opt/homebrew/bin/plantuml" }.contains(
                "/opt/homebrew/bin/plantuml"
            )
        )
        #expect(settings.hint(path: "/usr/bin") { _ in false }.contains("brew install plantuml"))
    }

    @Test func theHintNamesTheServerADiagramIsSentTo() {
        #expect(
            PlantUMLSettings(mode: .server, server: "https://plantuml.example.com/plantuml").hint(path: nil) { _ in
                false
            }
            .contains("plantuml.example.com")
        )
        #expect(
            PlantUMLSettings(mode: .server, server: "plantuml.example.com").hint(path: nil) { _ in false }.contains(
                "https://"
            )
        )
        #expect(PlantUMLSettings(mode: .server).hint(path: nil) { _ in false }.hasPrefix("Enter the address"))
    }

    @Test func offSaysTheBlocksStayCode() {
        #expect(
            PlantUMLSettings(mode: .off, command: "plantuml").hint(path: nil) { _ in true }
                == "PlantUML blocks show as code."
        )
    }
}
