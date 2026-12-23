import Foundation

/// The link under a character of the markdown source, for a ⌘-click to follow it as a click in the preview
/// would: `[text](target)` (an image's too), `[[page]]` and a web address, bare or in `<…>`.
public enum SourceLinks {
    /// `[text](target)`, the target being its first group.
    static let markdown = NSRegularExpression(constant: #"!?\[[^\]\n]*\]\(([^)\n]*)\)"#)
    /// A bare web address: punctuation at the end is the sentence's, not the address's.
    static let web = NSRegularExpression(constant: #"https?://[^\s<>()\[\]]*[^\s<>()\[\].,;:!?'"]"#)

    /// The link at `index` (UTF-16) in `text`: a `[[page]]` as its `folio://wiki` URL, a markdown link as
    /// its target (relative to the file when it has no scheme). Nil when the character is in none.
    public static func link(at index: Int, in text: String) -> URL? {
        let string = text as NSString
        guard index >= 0, index < string.length else { return nil }
        let line = string.lineRange(for: NSRange(location: index, length: 0))
        func holds(_ range: NSRange) -> Bool { NSLocationInRange(index, range) }

        let wiki = WikiLinks.find(in: string.substring(with: line))
        if let found = wiki.first(where: { holds($0.range.shifted(by: line.location)) }) {
            return found.link.url
        }
        if let match = markdown.matches(in: text, range: line).first(where: { holds($0.range) }) {
            return url(target: string.substring(with: match.range(at: 1)))
        }
        if let match = web.matches(in: text, range: line).first(where: { holds($0.range) }) {
            return URL(string: string.substring(with: match.range))
        }
        return nil
    }

    /// The URL of what is between a link's parentheses: `<a b.md>` or `a.md "title"`.
    private static func url(target: String) -> URL? {
        var destination = target.trimmingCharacters(in: .whitespaces)
        if destination.hasPrefix("<"), let end = destination.firstIndex(of: ">") {
            destination = String(destination[destination.index(after: destination.startIndex)..<end])
        } else if let space = destination.firstIndex(where: \.isWhitespace) {
            destination = String(destination[..<space])
        }
        guard !destination.isEmpty else { return nil }
        return URL(string: destination)
            ?? destination.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
    }
}
