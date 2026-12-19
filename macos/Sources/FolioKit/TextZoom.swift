import AppKit

/// How large the document's text is drawn (View ▸ Bigger Text, Smaller Text, Actual Size, or a pinch):
/// a scale on the text of the preview and the source, for every window. The cards keep their size.
///
/// The text is built at its actual size and then scaled (`apply`), so the builders keep their own
/// sizes and the scale is one rule in one place.
public enum TextZoom {
    /// The sizes the keys step through, as a browser's do.
    public static let levels: [CGFloat] = [0.5, 0.67, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    /// How far a pinch goes (the sum of its magnification) for one step.
    public static let pinchStep: CGFloat = 0.15

    /// The level nearest to `scale`: what a kept value that is not a level, or none (0), is read as.
    public static func level(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite, scale > 0 else { return 1 }
        return levels.min { abs($0 - scale) < abs($1 - scale) } ?? 1
    }

    /// One step bigger, or nil at the largest.
    public static func bigger(_ scale: CGFloat) -> CGFloat? {
        levels.first { $0 > level(scale) }
    }

    /// One step smaller, or nil at the smallest.
    public static func smaller(_ scale: CGFloat) -> CGFloat? {
        levels.last { $0 < level(scale) }
    }

    /// A pinch that has gathered `gathered` (spread positive, pinch negative): the scale after one step for
    /// each whole `pinchStep`, and what is left over for the next event. At either end the rest is dropped,
    /// so pinching back starts at once.
    public static func pinch(_ scale: CGFloat, gathered: CGFloat) -> (scale: CGFloat, left: CGFloat) {
        var scale = level(scale)
        var left = gathered
        while abs(left) >= pinchStep {
            guard let next = left > 0 ? bigger(scale) : smaller(scale) else { return (scale, 0) }
            scale = next
            left -= left > 0 ? pinchStep : -pinchStep
        }
        return (scale, left)
    }

    /// `scale` as the menu says it: "125%".
    public static func percent(_ scale: CGFloat) -> String {
        "\(Int((level(scale) * 100).rounded()))%"
    }

    /// `font` at `scale` times its size, with its weight, slant and design.
    public static func scaled(_ font: NSFont, by scale: CGFloat) -> NSFont {
        NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
    }

    /// `style` with its spacing, indents, line heights and tab stops at `scale`. The blocks of a table keep
    /// their borders and padding.
    public static func scaled(_ style: NSParagraphStyle, by scale: CGFloat) -> NSParagraphStyle {
        guard let copy = style.mutableCopy() as? NSMutableParagraphStyle else { return style }
        copy.lineSpacing = style.lineSpacing * scale
        copy.paragraphSpacing = style.paragraphSpacing * scale
        copy.paragraphSpacingBefore = style.paragraphSpacingBefore * scale
        copy.headIndent = style.headIndent * scale
        copy.firstLineHeadIndent = style.firstLineHeadIndent * scale
        copy.tailIndent = style.tailIndent * scale
        copy.minimumLineHeight = style.minimumLineHeight * scale
        copy.maximumLineHeight = style.maximumLineHeight * scale
        copy.defaultTabInterval = style.defaultTabInterval * scale
        copy.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location * scale, options: $0.options) }
        return copy
    }

    /// Scales every font and paragraph style of `text` by `scale`, in place. The characters stay as they are,
    /// so a map of where they came from still holds. At 1 nothing is touched.
    public static func apply(_ scale: CGFloat, to text: NSMutableAttributedString) {
        guard scale != 1, text.length > 0 else { return }
        let whole = NSRange(location: 0, length: text.length)
        // Many runs share one style or font: each is scaled once.
        var styles: [ObjectIdentifier: NSParagraphStyle] = [:]
        var fonts: [ObjectIdentifier: NSFont] = [:]
        var changes: [(NSAttributedString.Key, Any, NSRange)] = []
        text.enumerateAttribute(.font, in: whole) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let new = fonts[ObjectIdentifier(font)] ?? scaled(font, by: scale)
            fonts[ObjectIdentifier(font)] = new
            changes.append((.font, new, range))
        }
        text.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
            guard let style = value as? NSParagraphStyle else { return }
            let new = styles[ObjectIdentifier(style)] ?? scaled(style, by: scale)
            styles[ObjectIdentifier(style)] = new
            changes.append((.paragraphStyle, new, range))
        }
        text.beginEditing()
        for (key, value, range) in changes { text.addAttribute(key, value: value, range: range) }
        text.endEditing()
    }
}
