import AppKit
import FolioKit

/// Looks shared by the annotation views. Chrome follows the system, with the theme's accent; Folio's own colour is
/// for content, so the avatars (who wrote it) are purple and blue, and everything else is system grey.
enum AnnotationStyle {
    /// A card, and the column of cards beside the text: 280 wide with a 24 margin to the window
    /// edge, as the page's own pane was.
    static let gutterWidth: CGFloat = 280
    static let paneWidth: CGFloat = 304
    static let cardWidth: CGFloat = 272
    static let cardPadding: CGFloat = 12
    static let avatarSize: CGFloat = 28

    static let cardFill = AppConfig.color(\.card)

    /// Floating pieces over the text (the open card, the comment button, the toast).
    static let floatFill = AppConfig.color(\.float)

    /// Changed in the file since the last commit (design/tokens.json `diff`): red and green mean only this, in the bars
    /// beside the text and in what an open change shows.
    static let added = AppConfig.color(\.diffAdded)
    static let removed = AppConfig.color(\.diffRemoved)

    /// How loud a change's bar is: quiet at rest, faded when something explains it, full when it is hovered, open or
    /// under the caret.
    enum Emphasis { case rest, faded, strong }

    /// A change's bar beside the text, at half strength: a reworded line is the label colour (so only what is new is
    /// green, and a file with many edits has no stripe of orange), a removal is red.
    static func bar(_ kind: LineChange.Kind, _ emphasis: Emphasis = .rest) -> NSColor {
        switch (kind, emphasis) {
        case (.added, .rest): return added.withAlphaComponent(0.55)
        case (.added, .faded): return added.withAlphaComponent(0.25)
        case (.added, .strong): return added.withAlphaComponent(0.9)
        case (.changed, .rest): return NSColor.labelColor.withAlphaComponent(0.2)
        case (.changed, .faded): return NSColor.labelColor.withAlphaComponent(0.1)
        case (.changed, .strong): return NSColor.labelColor.withAlphaComponent(0.55)
        case (.deleted, .rest): return removed.withAlphaComponent(0.6)
        case (.deleted, .faded): return removed.withAlphaComponent(0.25)
        case (.deleted, .strong): return removed.withAlphaComponent(0.9)
        }
    }

    /// The faint band behind the lines of a change that is hovered: the accent, as the caret's band.
    static let band = accent.withAlphaComponent(0.04)

    /// A suggestion takes words out in the red of a removal and puts in the green of an addition, in lines (struck,
    /// underlined) and not blocks; only the one in focus gets a tint.
    static let suggestionTint: CGFloat = 0.12

    /// Comments and highlights: a tint of this behind the words.
    static let comment = AppConfig.color(\.comment)

    /// The theme's accent (its diagrams' accent), in place of the system's: a card in focus, a field
    /// being typed in, what is new, the file the sidebar shows, links to pages.
    static let accent = AppConfig.color(\.diagramAccent)

    /// The selection in the text, in the theme's accent instead of the system's blue.
    static let selection = accent.withAlphaComponent(0.3)

    /// The selection in the text while the text does not have the keyboard (the comment form has it, or
    /// another window): a soft band in the theme's accent instead of the system's grey.
    static let blurredSelection = accent.withAlphaComponent(0.18)

    /// The colour a text view's layout manager fills a background with: `blurredSelection` for the
    /// system's unfocused selection, any other as it is.
    static func textBackground(_ color: NSColor) -> NSColor {
        [.unemphasizedSelectedTextBackgroundColor, .unemphasizedSelectedContentBackgroundColor].contains(color)
            ? blurredSelection : color
    }

    /// The look of the small things that float over the text, the Comment button and the toast: a
    /// capsule with a hairline edge, lifted off the page by a soft shadow.
    static func liftFloatingPill(_ layer: CALayer?) {
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.masksToBounds = false
    }

    static func drawFloatingPill(in bounds: NSRect) {
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: bounds.height / 2,
            yRadius: bounds.height / 2
        )
        floatFill.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    static let authorFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let timeFont = NSFont.systemFont(ofSize: 11)
    static let bodyFont = NSFont.systemFont(ofSize: 12)

    /// Card text greys: what a card says, the note under its rule, and its times and counts. The same in
    /// light and dark: the system's tertiary grey is about 2:1 on a dark card in every theme, too faint to read.
    static let bodyColor = NSColor.labelColor
    static let noteColor = NSColor.secondaryLabelColor
    static let metaColor = NSColor.secondaryLabelColor

    // MARK: people

    static func displayName(_ author: String) -> String { author == "me" ? "You" : author }

    private static let avatarColors: [NSColor] = [
        Tokens.avatarYou, Tokens.avatarCyan, Tokens.avatarPink, Tokens.avatarViolet,
    ]

    static func avatarColor(for name: String) -> NSColor {
        if name == "You" { return avatarColors[0] }
        var hash: UInt32 = 0
        for scalar in name.unicodeScalars { hash = hash &* 31 &+ scalar.value }
        return avatarColors[1 + Int(hash) % (avatarColors.count - 1)]
    }

    static func initials(for name: String) -> String {
        if name == "You" { return "Y" }
        let words = name.split(whereSeparator: \.isWhitespace)
        let letters = words.count > 1 ? String(words[0].prefix(1) + words[1].prefix(1)) : String(name.prefix(2))
        return letters.uppercased()
    }

    // MARK: text

    private static let isoParsers: [ISO8601DateFormatter] = {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return [plain, fractional]
    }()

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    /// The time of day, as the page showed it.
    static func time(_ iso: String) -> String {
        guard let date = isoParsers.lazy.compactMap({ $0.date(from: iso) }).first else { return "" }
        return clock.string(from: date)
    }

    /// Card text is markdown: emphasis, code and links render, line breaks stay.
    static func markdown(_ text: String, font: NSFont, color: NSColor, italic: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = (font.pointSize * 1.55).rounded()
        paragraph.lineBreakMode = .byWordWrapping
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSAttributedString(string: text, attributes: base)
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var attributes = base
            var traits: NSFontDescriptor.SymbolicTraits = italic ? [.italic] : []
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
                if intent.contains(.code) {
                    attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.95, weight: .regular)
                    attributes[.backgroundColor] = NSColor.quaternaryLabelColor
                }
            }
            if !traits.isEmpty, (attributes[.font] as? NSFont)?.isFixedPitch != true {
                let descriptor = font.fontDescriptor.withSymbolicTraits(traits)
                attributes[.font] = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
            }
            if let link = run.link {
                attributes[.link] = link
                attributes[.foregroundColor] = NSColor.linkColor
            }
            result.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return result
    }

    /// The height `text` takes at `width`.
    static func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        guard text.length > 0, width > 0 else { return 0 }
        let box = text.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(box.height)
    }
}
