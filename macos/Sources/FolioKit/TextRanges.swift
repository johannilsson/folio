import AppKit

/// What the text code asks of a string's UTF-16 offsets, which are what AppKit's text system counts in.
extension NSString {
    /// The character that ends a line.
    public static let lineBreak = unichar(UInt8(ascii: "\n"))

    /// All of the string.
    public var fullRange: NSRange { NSRange(location: 0, length: length) }

    /// Whether the character at `index` is white space or a line break.
    public func isBlank(at index: Int) -> Bool {
        guard let scalar = Unicode.Scalar(character(at: index)) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// `range` without the blank space at its ends; empty when there is nothing else in it.
    public func trimmingBlanks(_ range: NSRange) -> NSRange {
        var start = range.location
        var end = range.upperBound
        while start < end, isBlank(at: start) { start += 1 }
        while end > start, isBlank(at: end - 1) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    /// `range` with the blank space on either side of it.
    public func includingBlanks(around range: NSRange) -> NSRange {
        var start = range.location
        var end = range.upperBound
        while start > 0, isBlank(at: start - 1) { start -= 1 }
        while end < length, isBlank(at: end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }
}

extension NSAttributedString {
    /// All of the text.
    public var fullRange: NSRange { NSRange(location: 0, length: length) }
}

extension NSRange {
    /// The same range, `offset` further on.
    public func shifted(by offset: Int) -> NSRange {
        NSRange(location: location + offset, length: length)
    }
}

extension NSParagraphStyle {
    /// A copy of the style with `change` made to it.
    public func with(_ change: (NSMutableParagraphStyle) -> Void) -> NSParagraphStyle {
        let copy = NSMutableParagraphStyle()
        copy.setParagraphStyle(self)
        change(copy)
        return copy
    }
}

extension NSRegularExpression {
    /// An expression written in the code: a pattern that does not compile is a mistake there, so it stops the app.
    convenience init(constant pattern: String) {
        do {
            try self.init(pattern: pattern)
        } catch {
            preconditionFailure("\(pattern) is not a regular expression: \(error)")
        }
    }

    /// Whether the expression matches somewhere in `text`.
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: (text as NSString).fullRange) != nil
    }
}
