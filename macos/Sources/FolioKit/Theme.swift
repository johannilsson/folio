import AppKit

/// One of Folio's themes (design/tokens.json, `Tokens.themes`): the colours of the text background,
/// the cards, diagrams and code, each for the light and the dark look. Chrome and the text itself
/// follow the system in every theme.
public struct Theme: Equatable {
    /// A colour for the light look and one for the dark.
    public struct Shade: Equatable {
        public let light: UInt32
        public let dark: UInt32

        init(_ light: UInt32, _ dark: UInt32) {
            self.light = light
            self.dark = dark
        }

        public func color(dark: Bool) -> NSColor { Tokens.color(dark ? self.dark : light) }
    }

    /// What the theme is kept as (`folio`), and what the reader sees (`Folio`).
    public let id: String
    public let name: String
    public let background: Shade
    public let card: Shade
    public let float: Shade
    /// Changed in the file since the last commit: red and green mean only this.
    public let diffAdded: Shade
    public let diffChanged: Shade
    public let diffRemoved: Shade
    /// A suggestion's marks in the text, and comments and highlights.
    public let suggestion: Shade
    public let comment: Shade
    public let diagramNode: Shade
    public let diagramBorder: Shade
    public let diagramText: Shade
    public let diagramLine: Shade
    public let diagramAccent: Shade
    public let diagramCluster: Shade
    public let syntaxKeyword: Shade
    public let syntaxString: Shade
    public let syntaxNumber: Shade
    public let syntaxComment: Shade
    public let syntaxTitle: Shade
    public let syntaxName: Shade

    /// The theme kept as `id`; Folio's own (the first) when none is kept or it is no longer one of them.
    public static func named(_ id: String?) -> Theme {
        Tokens.themes.first { $0.id == id } ?? Tokens.themes[0]
    }

    /// A colour that, each time it is drawn, is `shade` of the theme `current` gives, for the look it is
    /// drawn in: a view drawn again after the theme changes takes the new one.
    public static func color(_ shade: KeyPath<Theme, Shade>, of current: @escaping () -> Theme) -> NSColor {
        NSColor(name: nil) { appearance in
            current()[keyPath: shade].color(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
    }
}
