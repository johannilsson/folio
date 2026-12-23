import AppKit
import FolioKit
import Testing

@Suite struct TokensTests {
    func hex(_ color: NSColor, in appearance: NSAppearance.Name) -> String {
        var resolved: NSColor?
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        let c = resolved!
        return String(
            format: "#%02x%02x%02x",
            Int((c.redComponent * 255).rounded()),
            Int((c.greenComponent * 255).rounded()),
            Int((c.blueComponent * 255).rounded())
        )
    }

    @Test func aThemesColourFollowsTheAppearance() {
        let background = Theme.color(\.background) { Theme.named("folio") }
        #expect(hex(background, in: .aqua) == "#ffffff")
        #expect(hex(background, in: .darkAqua) == "#1a1a1a")
    }

    @Test func aThemesColourFollowsTheThemeWhenDrawnAgain() {
        final class Current { var theme = Theme.named("folio") }
        let current = Current()
        let background = Theme.color(\.background) { current.theme }
        #expect(hex(background, in: .aqua) == "#ffffff")
        current.theme = Theme.named("solarized")
        #expect(hex(background, in: .aqua) == "#fdf6e3")
        #expect(hex(background, in: .darkAqua) == "#002b36")
    }

    @Test func folioIsTheDefaultAndStandsInForAThemeThatIsGone() {
        #expect(Theme.named(nil).id == "folio")
        #expect(Theme.named("gone").id == "folio")
        #expect(Theme.named("sepia").name == "Sepia")
    }

    @Test func eachThemeHasItsOwnID() {
        #expect(Set(Tokens.themes.map(\.id)).count == Tokens.themes.count)
        #expect(Tokens.themes.count > 1)
    }

    @Test func aSingleColourIsTheSameInBoth() {
        #expect(hex(Tokens.avatarYou, in: .aqua) == "#6366f1")
        #expect(hex(Tokens.avatarYou, in: .darkAqua) == "#6366f1")
    }
}
