import AppKit

/// Colours the markdown source: headings, emphasis, code, links, quotes, list markers, fences, tables.
/// The text is in the preview's font; code and tables are monospaced.
/// Line by line, with one piece of state (inside a fenced block) and the tables found first (`tables(in:)`),
/// which is all the editor needs.
/// It sets attributes on the text storage and never touches the characters.
public enum MarkdownHighlighter {
    // The preview's sizes: its body text, and its code a little smaller.
    static let fontSize: CGFloat = 15

    public static let regular = NSFont.systemFont(ofSize: fontSize)
    private static let strong = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    /// Code and tables.
    public static let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private static let marker = NSColor.tertiaryLabelColor
    private static let quote = NSColor.secondaryLabelColor
    private static let code = NSColor.systemOrange.blended(withFraction: 0.35, of: .labelColor) ?? .systemOrange
    private static let link = NSColor.systemBlue

    // One pass over a line's text for the inline forms. Not a full CommonMark parse: the
    // forms below, in the order they should win.
    private static let inline: [(NSRegularExpression, (NSMutableAttributedString, NSRange) -> Void)] = [
        (
            try! NSRegularExpression(pattern: "`[^`\\n]+`"),
            { text, range in
                text.addAttribute(.font, value: mono, range: range)
                text.addAttribute(.foregroundColor, value: code, range: range)
                text.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor, range: range)
            }
        ),
        (
            try! NSRegularExpression(pattern: "\\*\\*[^*\\n]+\\*\\*|__[^_\\n]+__"),
            { text, range in
                text.addAttribute(.font, value: strong, range: range)
            }
        ),
        (
            try! NSRegularExpression(pattern: "(?<![*\\w])\\*[^*\\s][^*\\n]*\\*(?![*\\w])|(?<![_\\w])_[^_\\s][^_\\n]*_(?![_\\w])"),
            { text, range in
                text.addAttribute(.obliqueness, value: 0.2, range: range)
            }
        ),
        (
            try! NSRegularExpression(pattern: "!?\\[[^\\]\\n]*\\]\\([^)\\n]*\\)"),
            { text, range in
                text.addAttribute(.foregroundColor, value: link, range: range)
            }
        ),
        (
            try! NSRegularExpression(pattern: "<https?://[^>\\s]+>"),
            { text, range in
                text.addAttribute(.foregroundColor, value: link, range: range)
            }
        ),
        // A bare address, as `SourceLinks` reads it: punctuation at the end is the sentence's.
        (
            try! NSRegularExpression(pattern: "https?://[^\\s<>()\\[\\]]*[^\\s<>()\\[\\].,;:!?'\"]"),
            { text, range in
                text.addAttribute(.foregroundColor, value: link, range: range)
            }
        ),
        (
            try! NSRegularExpression(pattern: "\\[\\[[^\\[\\]\\n]+\\]\\]"),
            { text, range in
                text.addAttribute(.foregroundColor, value: link, range: range)
            }
        ),
    ]

    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6})([ \\t].*)?$")
    private static let fence = try! NSRegularExpression(pattern: "^\\s{0,3}(```|~~~)")
    private static let listMarker = try! NSRegularExpression(pattern: "^\\s*([-*+]|\\d{1,9}[.)])[ \\t]")
    private static let delimiter = try! NSRegularExpression(pattern: "^\\s{0,3}\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?\\s*$")
    private static let rule = try! NSRegularExpression(pattern: "^\\s{0,3}([-*_])(\\s*\\1){2,}\\s*$")

    /// Each line of `text`, without its line break, and where it is.
    private static func lines(of text: NSString) -> [(text: String, range: NSRange)] {
        var lines: [(text: String, range: NSRange)] = []
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            lines.append((text.substring(with: range), range))
        }
        return lines
    }

    private static func isDelimiter(_ line: String) -> Bool {
        line.contains("|") && delimiter.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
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
            if fence.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil { inFence.toggle() }
            guard !inFence, line.contains("|"), index + 1 < lines.count, isDelimiter(lines[index + 1].text) else {
                index += 1
                continue
            }
            var last = index + 1
            while last + 1 < lines.count, lines[last + 1].text.contains("|"),
                !lines[last + 1].text.trimmingCharacters(in: .whitespaces).isEmpty
            { last += 1 }
            tables.append(
                NSRange(location: lines[index].range.location, length: lines[last].range.upperBound - lines[index].range.location)
            )
            index = last + 1
        }
        return tables
    }

    /// Gives all of `storage` its look, its text at `zoom` (`TextZoom`).
    public static func apply(to storage: NSTextStorage, zoom: CGFloat = 1) {
        let whole = NSRange(location: 0, length: storage.length)
        let text = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes([.font: regular, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph], range: whole)

        let tables = tables(in: storage.string)
        var inFence = false
        for (line, lineRange) in lines(of: text) {
            let local = NSRange(location: 0, length: (line as NSString).length)

            func styleInline() {
                for (expression, style) in inline {
                    expression.enumerateMatches(in: line, range: local) { match, _, _ in
                        guard let match else { return }
                        style(storage, NSRange(location: lineRange.location + match.range.location, length: match.range.length))
                    }
                }
            }

            if fence.firstMatch(in: line, range: local) != nil {
                inFence.toggle()
                storage.addAttributes([.foregroundColor: marker, .font: mono], range: lineRange)
                continue
            }
            if inFence {
                storage.addAttributes([.foregroundColor: code, .font: mono], range: lineRange)
                continue
            }
            // A table stays monospaced so that its columns line up, and its lines run past the edge
            // rather than wrap: the editor scrolls it sideways.
            if tables.contains(where: { NSLocationInRange(lineRange.location, $0) }) {
                styleInline()
                storage.addAttributes([.font: mono, .paragraphStyle: table], range: lineRange)
                if isDelimiter(line) { storage.addAttribute(.foregroundColor, value: marker, range: lineRange) }
                continue
            }
            if rule.firstMatch(in: line, range: local) != nil {
                storage.addAttribute(.foregroundColor, value: marker, range: lineRange)
                continue
            }
            if let match = heading.firstMatch(in: line, range: local) {
                storage.addAttribute(.font, value: strong, range: lineRange)
                let hashes = match.range(at: 1)
                storage.addAttribute(
                    .foregroundColor,
                    value: marker,
                    range: NSRange(location: lineRange.location + hashes.location, length: hashes.length)
                )
                continue
            }
            if line.hasPrefix(">") || line.drop(while: { $0 == " " }).hasPrefix(">") {
                storage.addAttribute(.foregroundColor, value: quote, range: lineRange)
            }
            if let match = listMarker.firstMatch(in: line, range: local) {
                let bullet = match.range(at: 1)
                storage.addAttribute(
                    .foregroundColor,
                    value: marker,
                    range: NSRange(location: lineRange.location + bullet.location, length: bullet.length)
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
    public static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 22
        style.maximumLineHeight = 22
        return style
    }()

    /// A table's lines: as the text's, but cut at the edge instead of wrapped.
    static let table: NSParagraphStyle = {
        let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
        style.lineBreakMode = .byClipping
        return style
    }()
}
