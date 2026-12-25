import CoreGraphics

/// How a table in the source scrolls sideways when its lines are wider than the text. `offset` is how far
/// it is scrolled, `natural` how wide its widest line is, `visible` how wide the text is.
public enum TableScroll {
    /// `offset` kept to what the table can scroll: none when it fits.
    public static func clamped(_ offset: CGFloat, natural: CGFloat, visible: CGFloat) -> CGFloat {
        max(0, min(offset, natural - visible))
    }

    /// The offset that shows `x` (a place in the table, unscrolled) with `margin` beside it, moving as
    /// little as it can: the caret, typed or moved past the edge, stays in view.
    public static func revealing(
        _ x: CGFloat,
        from offset: CGFloat,
        natural: CGFloat,
        visible: CGFloat,
        margin: CGFloat = 24
    ) -> CGFloat {
        var wanted = offset
        if x - offset < margin { wanted = x - margin }
        if x - offset > visible - margin { wanted = x - visible + margin }
        return clamped(wanted, natural: natural, visible: visible)
    }

    /// The thumb of the bar under a table that is wider than the text: where it starts and how wide it is,
    /// as fractions of the visible width. Nil when the table fits.
    public static func thumb(offset: CGFloat, natural: CGFloat, visible: CGFloat) -> (start: CGFloat, width: CGFloat)? {
        guard natural > visible, natural > 0 else { return nil }
        return (clamped(offset, natural: natural, visible: visible) / natural, visible / natural)
    }
}
