import AppKit

/// Colours the markdown source: headings, emphasis, code, links, quotes, list markers, fences, tables.
/// The text is in the preview's font; code and tables are monospaced.
/// Line by line, with two pieces of state (inside a fenced block, inside a table), which is all the editor needs.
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
        (try! NSRegularExpression(pattern: "`[^`\\n]+`"), { text, range in
            text.addAttribute(.font, value: mono, range: range)
            text.addAttribute(.foregroundColor, value: code, range: range)
            text.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor, range: range)
        }),
        (try! NSRegularExpression(pattern: "\\*\\*[^*\\n]+\\*\\*|__[^_\\n]+__"), { text, range in
            text.addAttribute(.font, value: strong, range: range)
        }),
        (try! NSRegularExpression(pattern: "(?<![*\\w])\\*[^*\\s][^*\\n]*\\*(?![*\\w])|(?<![_\\w])_[^_\\s][^_\\n]*_(?![_\\w])"), { text, range in
            text.addAttribute(.obliqueness, value: 0.2, range: range)
        }),
        (try! NSRegularExpression(pattern: "!?\\[[^\\]\\n]*\\]\\([^)\\n]*\\)"), { text, range in
            text.addAttribute(.foregroundColor, value: link, range: range)
        }),
        (try! NSRegularExpression(pattern: "<https?://[^>\\s]+>"), { text, range in
            text.addAttribute(.foregroundColor, value: link, range: range)
        }),
        // A bare address, as `SourceLinks` reads it: punctuation at the end is the sentence's.
        (try! NSRegularExpression(pattern: "https?://[^\\s<>()\\[\\]]*[^\\s<>()\\[\\].,;:!?'\"]"), { text, range in
            text.addAttribute(.foregroundColor, value: link, range: range)
        }),
        (try! NSRegularExpression(pattern: "\\[\\[[^\\[\\]\\n]+\\]\\]"), { text, range in
            text.addAttribute(.foregroundColor, value: link, range: range)
        }),
    ]

    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6})([ \\t].*)?$")
    private static let fence = try! NSRegularExpression(pattern: "^\\s{0,3}(```|~~~)")
    private static let listMarker = try! NSRegularExpression(pattern: "^\\s*([-*+]|\\d{1,9}[.)])[ \\t]")
    private static let delimiter = try! NSRegularExpression(pattern: "^\\s{0,3}\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?\\s*$")
    private static let rule = try! NSRegularExpression(pattern: "^\\s{0,3}([-*_])(\\s*\\1){2,}\\s*$")

    /// Gives all of `storage` its look.
    public static func apply(to storage: NSTextStorage) {
        let whole = NSRange(location: 0, length: storage.length)
        let text = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes([.font: regular, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph], range: whole)

        var lines: [(text: String, range: NSRange)] = []
        text.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            lines.append((text.substring(with: lineRange), lineRange))
        }
        func isDelimiter(_ index: Int) -> Bool {
            guard index < lines.count, lines[index].text.contains("|") else { return false }
            return delimiter.firstMatch(in: lines[index].text, range: NSRange(location: 0, length: (lines[index].text as NSString).length)) != nil
        }

        var inFence = false
        var inTable = false
        for (index, (line, lineRange)) in lines.enumerated() {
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
            // A table (GitHub's: a row, then a `---|---` row, then rows up to a blank line) stays
            // monospaced so that its columns line up, and its lines run past the edge rather than wrap.
            if inTable, !line.contains("|") || line.trimmingCharacters(in: .whitespaces).isEmpty { inTable = false }
            if !inTable, line.contains("|"), isDelimiter(index + 1) { inTable = true }
            if inTable {
                styleInline()
                storage.addAttributes([.font: mono, .paragraphStyle: table], range: lineRange)
                if isDelimiter(index) { storage.addAttribute(.foregroundColor, value: marker, range: lineRange) }
                continue
            }
            if rule.firstMatch(in: line, range: local) != nil {
                storage.addAttribute(.foregroundColor, value: marker, range: lineRange)
                continue
            }
            if let match = heading.firstMatch(in: line, range: local) {
                storage.addAttribute(.font, value: strong, range: lineRange)
                let hashes = match.range(at: 1)
                storage.addAttribute(.foregroundColor, value: marker, range: NSRange(location: lineRange.location + hashes.location, length: hashes.length))
                continue
            }
            if line.hasPrefix(">") || line.drop(while: { $0 == " " }).hasPrefix(">") {
                storage.addAttribute(.foregroundColor, value: quote, range: lineRange)
            }
            if let match = listMarker.firstMatch(in: line, range: local) {
                let bullet = match.range(at: 1)
                storage.addAttribute(.foregroundColor, value: marker, range: NSRange(location: lineRange.location + bullet.location, length: bullet.length))
            }
            styleInline()
        }
        storage.endEditing()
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
