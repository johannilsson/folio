import Foundation

/// Which lines of the source are in a fenced block of code, read from the first line on, one at a time.
struct SourceFences {
    /// What a line is.
    enum Part: Equatable {
        case text
        /// The fence that opens a block, with the language after it in lower case (empty if there is none).
        case opening(language: String)
        case code
        case closing
    }

    private static let opening = NSRegularExpression(constant: #"^\s{0,3}(`{3,}|~{3,})[ \t]*([^\s`]*)"#)
    private static let closing = NSRegularExpression(constant: #"^\s{0,3}(`{3,}|~{3,})[ \t]*$"#)

    /// The marks that opened the block being read.
    private var open: String?

    /// What the next line is. A block closes on a line of only the character that opened it, at least as many.
    mutating func read(_ line: String) -> Part {
        let string = line as NSString
        if let open {
            guard let match = Self.closing.firstMatch(in: line, range: string.fullRange),
                string.substring(with: match.range(at: 1)).hasPrefix(open)
            else { return .code }
            self.open = nil
            return .closing
        }
        guard let match = Self.opening.firstMatch(in: line, range: string.fullRange) else { return .text }
        open = string.substring(with: match.range(at: 1))
        return .opening(language: string.substring(with: match.range(at: 2)).lowercased())
    }
}
