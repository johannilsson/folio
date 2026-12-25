import Foundation

/// A diagram or an image written in the source, which the source editor can show as a picture in place of its lines.
public struct SourcePicture: Equatable {
    public enum Kind: Equatable {
        case mermaid(String)
        case plantuml(String)
        case image(path: String, alt: String)
    }

    public let kind: Kind
    /// The block's whole lines: a fenced block from its opening fence to its closing one, or the one line of an image.
    /// It takes in the line break after the last line, if there is one.
    public let range: NSRange
    /// The first and last line of the block, counted from 0.
    public let lines: ClosedRange<Int>
    /// Whether `range` ends with a line break: if not, the block is the end of the text, and the caret may be after it.
    let endsWithBreak: Bool

    /// What is drawn for it, with images found from `base` (the folder of the file). Nil for a PlantUML block when
    /// nothing draws PlantUML, and for an image that is a relative path with no folder to start from.
    public func asset(base: URL?, plantUML: Bool) -> PreviewAsset? {
        switch kind {
        case .mermaid(let code): return PreviewAsset(.mermaid(code))
        case .plantuml(let code): return plantUML ? PreviewAsset(.plantuml(code)) : nil
        case .image(let path, _):
            if let url = URL(string: path), url.scheme != nil { return PreviewAsset(.image(url)) }
            guard let base else { return nil }
            return PreviewAsset(
                .image(URL(fileURLWithPath: path.removingPercentEncoding ?? path, relativeTo: base).standardizedFileURL)
            )
        }
    }

    /// What is written under an image, and what a diagram is called: an image's alt text.
    public var caption: String {
        if case .image(_, let alt) = kind { return alt }
        return ""
    }

    /// What the hint over the picture calls it.
    public var label: String {
        switch kind {
        case .mermaid: return "mermaid"
        case .plantuml: return "plantuml"
        case .image: return "image"
        }
    }

    public var isDiagram: Bool {
        if case .image = kind { return false }
        return true
    }
}

/// The rules for pictures in the source: which lines are one, when they show their text instead, and how big the
/// picture is. The view only draws them (`SourceTextView`).
public enum SourcePictures {
    private static let opening = NSRegularExpression(constant: #"^ {0,3}(`{3,}|~{3,})[ \t]*([^\s`]*)"#)
    private static let closing = NSRegularExpression(constant: #"^ {0,3}(`{3,}|~{3,})[ \t]*$"#)
    /// An image alone on its line: `![alt](path)`, with a title after the path if it has one.
    private static let image = NSRegularExpression(
        constant: #"^ {0,3}!\[([^\]]*)\]\([ \t]*([^)\s]+)(?:[ \t]+"[^"]*")?[ \t]*\)[ \t]*$"#
    )

    /// A fenced block being read.
    private struct Fence {
        /// The character of its marks, and how many there are.
        let mark: unichar
        let count: Int
        /// Where it started, in the text and by line.
        let start: Int
        let line: Int
        let language: String
        var code: [String] = []
    }

    /// The blocks of `text` that can be pictures: ` ```mermaid `, ` ```plantuml ` and images alone on a line, outside other
    /// fenced blocks. A fence that is never closed is not a block.
    public static func find(in text: String) -> [SourcePicture] {
        let string = text as NSString
        var found: [SourcePicture] = []
        var line = -1
        var fence: Fence?
        string.enumerateSubstrings(in: string.fullRange, options: .byLines) { substring, _, enclosing, _ in
            guard let substring else { return }
            line += 1
            let whole = (substring as NSString).fullRange
            if let open = fence {
                guard let match = closing.firstMatch(in: substring, range: whole),
                    (substring as NSString).substring(with: match.range(at: 1)).utf16.first == open.mark,
                    match.range(at: 1).length >= open.count
                else {
                    fence?.code.append(substring)
                    return
                }
                let range = NSRange(location: open.start, length: enclosing.upperBound - open.start)
                let code = open.code.joined(separator: "\n")
                let kind: SourcePicture.Kind? =
                    switch open.language {
                    case "mermaid": .mermaid(code)
                    case "plantuml": .plantuml(code)
                    default: nil
                    }
                if let kind {
                    found.append(
                        SourcePicture(
                            kind: kind,
                            range: range,
                            lines: open.line...line,
                            endsWithBreak: endsWithBreak(range, in: string)
                        )
                    )
                }
                fence = nil
            } else if let match = opening.firstMatch(in: substring, range: whole) {
                let mark = (substring as NSString).substring(with: match.range(at: 1))
                fence = Fence(
                    mark: mark.utf16.first ?? 0,
                    count: mark.utf16.count,
                    start: enclosing.location,
                    line: line,
                    language: (substring as NSString).substring(with: match.range(at: 2)).lowercased()
                )
            } else if let match = image.firstMatch(in: substring, range: whole) {
                found.append(
                    SourcePicture(
                        kind: .image(
                            path: (substring as NSString).substring(with: match.range(at: 2)),
                            alt: (substring as NSString).substring(with: match.range(at: 1))
                        ),
                        range: enclosing,
                        lines: line...line,
                        endsWithBreak: endsWithBreak(enclosing, in: string)
                    )
                )
            }
        }
        return found
    }

    private static func endsWithBreak(_ range: NSRange, in text: NSString) -> Bool {
        range.length > 0 && [0x0A, 0x0D].contains(text.character(at: range.upperBound - 1))
    }

    /// Whether the picture gives way to its text: the caret is in the block, or a selection takes in part of it.
    /// A caret on the line after the block is not in it.
    public static func opens(_ picture: SourcePicture, selection: NSRange) -> Bool {
        if selection.length > 0 { return NSIntersectionRange(selection, picture.range).length > 0 }
        if picture.endsWithBreak { return NSLocationInRange(selection.location, picture.range) }
        return selection.location >= picture.range.location && selection.location <= picture.range.upperBound
    }

    /// How a picture sits in the room the lines leave for it.
    public struct Fit: Equatable {
        /// The picture itself.
        public let size: CGSize
        /// The room it needs, with what is round it: a diagram's frame, an image's caption.
        public let slot: CGFloat

        /// A diagram's frame: room above and below it, and between the frame and the picture.
        public static let margin: CGFloat = 6
        public static let padding: CGFloat = 10
        /// What a caption takes under an image.
        public static let caption: CGFloat = 18
        /// The room is never less than the line numbers beside it need (the first, a "⋮" and the last).
        public static let least: CGFloat = 44

        /// `image` is the picture's own size; `width` is the width of the text. A picture is its own size (times
        /// the text's zoom) unless that is wider than the text, and then it is as wide as the text.
        public init(image: CGSize, diagram: Bool, captioned: Bool, width: CGFloat, zoom: CGFloat) {
            let room = max(1, diagram ? width - 2 * Self.padding : width)
            let scale = image.width > 0 ? min(zoom, room / image.width) : zoom
            size = CGSize(width: image.width * scale, height: image.height * scale)
            let around = 2 * Self.margin + (diagram ? 2 * Self.padding : 0)
            slot = max(Self.least, size.height + around + (captioned && !diagram ? Self.caption : 0))
        }
    }
}
