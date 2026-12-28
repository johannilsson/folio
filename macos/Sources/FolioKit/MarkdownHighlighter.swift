import AppKit

/// Colours the markdown source: headings, emphasis, code, links, quotes, list markers, fences, tables.
/// The text is in the preview's font; code and tables are monospaced.
/// Line by line, with one piece of state (inside a fenced block) and the tables found first (`tables(in:)`),
/// which is all the editor needs.
/// It sets attributes on the text storage and never touches the characters.
public enum MarkdownHighlighter {
    // The preview's sizes: its body text, and its code a little smaller.
    static let fontSize: CGFloat = 15

    /// Body text.
    public static let regular = NSFont.systemFont(ofSize: fontSize)
    private static let strong = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    /// Code and tables.
    public static let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private static let marker = NSColor.tertiaryLabelColor
    private static let quote = NSColor.secondaryLabelColor
    private static let code = NSColor.systemOrange.blended(withFraction: 0.35, of: .labelColor) ?? .systemOrange
    private static let link = NSColor.systemBlue

    /// A form inside a line, and what its text looks like.
    private struct InlineForm {
        let expression: NSRegularExpression
        let attributes: [NSAttributedString.Key: Any]
    }

    // One pass over a line's text for the inline forms. Not a full CommonMark parse: the
    // forms below, in the order they should win.
    private static let inlineForms = [
        InlineForm(
            expression: NSRegularExpression(constant: #"`[^`\n]+`"#),
            attributes: [.font: mono, .foregroundColor: code, .backgroundColor: NSColor.quaternaryLabelColor]
        ),
        InlineForm(
            expression: NSRegularExpression(constant: #"\*\*[^*\n]+\*\*|__[^_\n]+__"#),
            attributes: [.font: strong]
        ),
        InlineForm(
            expression: NSRegularExpression(
                constant: #"(?<![*\w])\*[^*\s][^*\n]*\*(?![*\w])|(?<![_\w])_[^_\s][^_\n]*_(?![_\w])"#
            ),
            attributes: [.obliqueness: 0.2]
        ),
        InlineForm(expression: SourceLinks.markdown, attributes: [.foregroundColor: link]),
        InlineForm(
            expression: NSRegularExpression(constant: #"<https?://[^>\s]+>"#),
            attributes: [.foregroundColor: link]
        ),
        InlineForm(expression: SourceLinks.web, attributes: [.foregroundColor: link]),
        InlineForm(
            expression: NSRegularExpression(constant: #"\[\[[^\[\]\n]+\]\]"#),
            attributes: [.foregroundColor: link]
        ),
    ]

    private static let heading = NSRegularExpression(constant: #"^(#{1,6})([ \t].*)?$"#)
    private static let fence = NSRegularExpression(constant: #"^\s{0,3}(```|~~~)"#)
    private static let listMarker = NSRegularExpression(constant: #"^\s*([-*+]|\d{1,9}[.)])[ \t]"#)
    private static let delimiter = NSRegularExpression(constant: #"^\s{0,3}\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#)
    private static let rule = NSRegularExpression(constant: #"^\s{0,3}([-*_])(\s*\1){2,}\s*$"#)

    /// A line without its line break, and where it is in the text.
    private struct Line {
        let text: String
        let range: NSRange
    }

    private static func lines(of text: NSString) -> [Line] {
        var lines: [Line] = []
        text.enumerateSubstrings(in: text.fullRange, options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            lines.append(Line(text: text.substring(with: range), range: range))
        }
        return lines
    }

    private static func isDelimiter(_ line: String) -> Bool {
        line.contains("|") && delimiter.matches(line)
    }

    /// The tables of `text`, outside fenced blocks, as GitHub reads them: a row with a bar, then a `---|---`
    /// row, then the rows up to a blank line or a line without a bar. Each from the start of its first row
    /// to the end of its last (without the line break).
    public static func tables(in text: String) -> [NSRange] {
        let lines = lines(of: text as NSString)
        var tables: [NSRange] = []
        var inFence = false
        var index = 0
        while index < lines.count {
            let line = lines[index].text
            if fence.matches(line) { inFence.toggle() }
            guard !inFence, line.contains("|"), index + 1 < lines.count, isDelimiter(lines[index + 1].text) else {
                index += 1
                continue
            }
            var last = index + 1
            while last + 1 < lines.count, lines[last + 1].text.contains("|"),
                !lines[last + 1].text.trimmingCharacters(in: .whitespaces).isEmpty
            { last += 1 }
            tables.append(
                NSRange(
                    location: lines[index].range.location,
                    length: lines[last].range.upperBound - lines[index].range.location
                )
            )
            index = last + 1
        }
        return tables
    }

    /// Gives all of `storage` its look, its text at `zoom` (`TextZoom`). Only the parts that look different are
    /// touched, so after an edit the rest of the text keeps its layout.
    public static func apply(to storage: NSTextStorage, zoom: CGFloat = 1) {
        let styled = NSMutableAttributedString(string: storage.string)
        style(styled, zoom: zoom)
        // The storage has the fonts AppKit falls back to for characters its font does not have (an arrow). Without
        // them here too, those characters would look different every time.
        styled.fixAttributes(in: styled.fullRange)
        storage.beginEditing()
        styled.enumerateAttributes(in: styled.fullRange) { wanted, range, _ in
            var stale: [NSRange] = []
            storage.enumerateAttributes(in: range) { has, part, _ in
                if !(has as NSDictionary).isEqual(to: wanted) { stale.append(part) }
            }
            for part in stale { storage.setAttributes(wanted, range: part) }
        }
        storage.endEditing()
    }

    private static func style(_ storage: NSMutableAttributedString, zoom: CGFloat) {
        let text = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes(
            [.font: regular, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
            range: storage.fullRange
        )

        let tables = tables(in: storage.string)
        var inFence = false
        for line in lines(of: text) {
            let text = line.text
            let local = (text as NSString).fullRange

            func styleInline() {
                for form in inlineForms {
                    for match in form.expression.matches(in: text, range: local) {
                        storage.addAttributes(form.attributes, range: match.range.shifted(by: line.range.location))
                    }
                }
            }

            if fence.matches(text) {
                inFence.toggle()
                storage.addAttributes([.foregroundColor: marker, .font: mono], range: line.range)
                continue
            }
            if inFence {
                storage.addAttributes([.foregroundColor: code, .font: mono], range: line.range)
                continue
            }
            // A table stays monospaced so that its columns line up, and its lines run past the edge
            // rather than wrap: the editor scrolls it sideways.
            if tables.contains(where: { NSLocationInRange(line.range.location, $0) }) {
                styleInline()
                storage.addAttributes([.font: mono, .paragraphStyle: table], range: line.range)
                if isDelimiter(text) { storage.addAttribute(.foregroundColor, value: marker, range: line.range) }
                continue
            }
            if rule.matches(text) {
                storage.addAttribute(.foregroundColor, value: marker, range: line.range)
                continue
            }
            if let match = heading.firstMatch(in: text, range: local) {
                storage.addAttribute(.font, value: strong, range: line.range)
                storage.addAttribute(
                    .foregroundColor,
                    value: marker,
                    range: match.range(at: 1).shifted(by: line.range.location)
                )
                continue
            }
            if text.drop(while: { $0 == " " }).hasPrefix(">") {
                storage.addAttribute(.foregroundColor, value: quote, range: line.range)
            }
            if let match = listMarker.firstMatch(in: text, range: local) {
                storage.addAttribute(
                    .foregroundColor,
                    value: marker,
                    range: match.range(at: 1).shifted(by: line.range.location)
                )
            }
            styleInline()
        }
        TextZoom.apply(zoom, to: storage)
        storage.endEditing()
    }

    /// What typing starts with, before the line is styled: the plain text's look at `zoom`.
    public static func typingAttributes(zoom: CGFloat) -> [NSAttributedString.Key: Any] {
        [
            .font: TextZoom.scaled(regular, by: zoom), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: TextZoom.scaled(paragraph, by: zoom),
        ]
    }

    /// The paragraph style the whole text uses: room between lines.
    public static let paragraph = NSParagraphStyle.default.with {
        $0.minimumLineHeight = 22
        $0.maximumLineHeight = 22
    }

    /// A table's lines: as the text's, but cut at the edge instead of wrapped.
    static let table = paragraph.with { $0.lineBreakMode = .byClipping }
}
