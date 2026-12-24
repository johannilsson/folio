import Foundation

/// The YAML block at the top of a file. The preview shows it as a small box of key and value rows
/// instead of reading it as markdown. The parsing is simple: top-level `key: value` pairs. A key with
/// no value on its line, such as one with a list written over several lines, is left out; an inline
/// `[a, b]` is shown as `a, b`.
public struct PreviewFrontmatter {
    /// One `key: value` line.
    public struct Entry {
        /// The key, without its colon.
        public var key: String
        /// Where the key is in the file.
        public var keyRange: NSRange
        /// The value as it is shown: without quotes, or the brackets of a list.
        public var value: String
        /// Where the value is in the file, when it is written there as it is shown.
        public var valueRange: NSRange?
    }

    /// From the opening `---` to the end of the closing one's line.
    public var range: NSRange
    /// Its keys with a value, in order.
    public var entries: [Entry]

    private static let block = NSRegularExpression(constant: #"^---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)"#)
    private static let pair = NSRegularExpression(constant: #"^([^\s:#-][^:]*):\s*(.*)$"#)

    /// The block at the top of `text`, or nil when it does not start with one.
    public static func split(_ text: String) -> PreviewFrontmatter? {
        let all = text as NSString
        guard let match = block.firstMatch(in: text, range: all.fullRange) else { return nil }
        let yaml = match.range(at: 1)
        var entries: [Entry] = []
        var lineStart = yaml.location
        for raw in (all.substring(with: yaml) as NSString).components(separatedBy: "\n") {
            defer { lineStart += (raw as NSString).length + 1 }
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let text = line as NSString
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if let match = pair.firstMatch(in: line, range: text.fullRange) {
                let key = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let rawValue = match.range(at: 2)
                let value = clean(text.substring(with: rawValue))
                let keyAt = text.range(of: key)
                var valueRange: NSRange?
                if !value.isEmpty {
                    let found = text.range(of: value, options: [], range: rawValue)
                    if found.location != NSNotFound { valueRange = found.shifted(by: lineStart) }
                }
                entries.append(
                    Entry(
                        key: key,
                        keyRange: keyAt.shifted(by: lineStart),
                        value: value,
                        valueRange: valueRange
                    )
                )
            }
            // Anything else is a list item or a continuation of a value: not shown.
        }
        return PreviewFrontmatter(range: match.range, entries: entries.filter { !$0.value.isEmpty })
    }

    private static func clean(_ value: String) -> String {
        var value = value.trimmingCharacters(in: .whitespaces)
        if value.range(of: "^[|>][+-]?$", options: .regularExpression) != nil { return "" }
        if value.hasPrefix("["), value.hasSuffix("]") { value = String(value.dropFirst().dropLast()) }
        if value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote {
            value = String(value.dropFirst().dropLast())
        }
        return value.trimmingCharacters(in: .whitespaces)
    }
}
