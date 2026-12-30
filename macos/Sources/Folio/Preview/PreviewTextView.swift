import AppKit
import FolioKit

/// A layout manager whose text backgrounds (inline code, marks, suggestions) stay where the text is:
/// the stock ones run to the edge of the line at a line break and a wrap, outside the text column.
final class PreviewLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>,
        count rectCount: Int,
        forCharacterRange charRange: NSRange,
        color: NSColor
    ) {
        let color = AnnotationStyle.textBackground(color)
        // A table's cells are painted the same way and are not text: the stock fill.
        let style =
            textStorage?.attribute(
                .paragraphStyle,
                at: min(charRange.location, max(0, (textStorage?.length ?? 1) - 1)),
                effectiveRange: nil
            ) as? NSParagraphStyle
        guard let container = textContainers.first, style?.textBlocks.isEmpty ?? true else {
            color.setFill()
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        // The rectangles are in the text view's coordinates; the layout is in the container's.
        let origin = firstTextView?.textContainerOrigin ?? .zero
        color.setFill()
        for index in 0..<rectCount {
            let rect = rectArray[index]
            // One rectangle may cover several lines (and the empty ones between paragraphs): each line on its own.
            let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = glyphRange(forBoundingRect: local, in: container)
            enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, _, _ in
                let top = max(local.minY, line.minY)
                let bottom = min(local.maxY, line.maxY)
                let left = max(local.minX, used.minX)
                let right = min(local.maxX, used.maxX)
                guard bottom > top, right > left else { return }
                NSRect(x: left + origin.x, y: top + origin.y, width: right - left, height: bottom - top).fill()
            }
        }
    }
}

/// The rendered document as an `NSTextView` the reader can select in but not edit. Like the source,
/// it is not in a scroll view of its own: `EditorScrollView` scrolls it with the comments pane, so it
/// is as tall as its text (`PreviewView` sets the height) and laid out whole (TextKit 1).
final class PreviewTextView: NSTextView {
    /// The mouse was pressed in the text, before the text view acts on it.
    var onPointer: (() -> Void)?
    /// The mouse was released: the character index under the caret, for a click that selected nothing.
    var onClick: ((Int?) -> Void)?
    /// The mouse moved over the text: the character under it, nil when it is not on a character.
    var onHover: ((Int?) -> Void)?
    /// A key press to offer the annotation shortcuts first. Returns whether it was used.
    var keyHandler: ((NSEvent) -> Bool)?

    /// How far the text column is in from each side of the text container: the text is a column in
    /// the middle, and tables and pictures may be wider than it. The blocks painted behind the text
    /// follow the column.
    var columnInset: CGFloat = 0 {
        didSet { if columnInset != oldValue { needsDisplay = true } }
    }

    /// The text changed since the last commit (`PreviewChanges`): left of the column, a green bar beside text
    /// added, an orange one beside text changed, and a red wedge where text was taken out, as in the source.
    var changes = PreviewChanges.empty {
        didSet {
            guard changes != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    /// The runs shown in place (`PreviewView.openChanges`): their bars are wider and outlined.
    var openChanges: Set<Int> = [] {
        didSet { if openChanges != oldValue { needsDisplay = true } }
    }

    /// A change bar was tapped: the id of its run.
    var onToggleChange: ((Int) -> Void)?

    /// The run under the mouse (its bar, or its text when it is open) or whose card the mouse is over: its
    /// text is tinted, as an annotation's is.
    var hoveredChange: Int? {
        didSet { if hoveredChange != oldValue { needsDisplay = true } }
    }
    /// The mouse moved onto a run or off it: its id.
    var onHoverChange: ((Int?) -> Void)?
    private var overChange: Int?

    /// Another file is shown: the mouse is over none of its changes until it moves, and is then reported again.
    func forgetHoveredChange() { overChange = nil }

    init() {
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        let storage = NSTextStorage()
        let layout = PreviewLayoutManager()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        selectedTextAttributes = [.backgroundColor: AnnotationStyle.selection]
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFindBar = false
        setAccessibilityIdentifier("preview")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// AppKit scrolls a text view's selection into view whenever the view is resized. This one is resized
    /// by the window (the pane sliding, room for inline cards), which must not scroll the window to the
    /// caret: the window is put back where it was.
    override func setFrameSize(_ newSize: NSSize) {
        let scrollView = enclosingScrollView
        let origin = scrollView?.contentView.bounds.origin
        super.setFrameSize(newSize)
        guard let scrollView, let origin, scrollView.contentView.bounds.origin != origin else { return }
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: blocks painted behind the text

    /// The frontmatter box, the background of code blocks, the bars beside quotes and the rules: what
    /// the text itself cannot draw, found by the attributes the builder put on the text.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layoutManager, let container = textContainer, storage.length > 0 else {
            return
        }
        let origin = textContainerOrigin
        let left = origin.x + columnInset
        let right = origin.x + container.size.width - columnInset
        let whole = storage.fullRange
        func box(_ range: NSRange) -> NSRect {
            var found = layoutManager.boundingRect(
                forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                in: container
            )
            found.origin.x += origin.x
            found.origin.y += origin.y
            return found
        }
        storage.enumerateAttribute(.folioBlock, in: whole) { value, range, _ in
            guard let block = PreviewBlock(attribute: value) else { return }
            let found = box(range)
            switch block {
            case .code, .box:
                let pad: CGFloat = 10
                // Both are the width of the text column: the bounding rect of a block can start further left (an empty
                // line, a picture above).
                let area = NSRect(x: left, y: found.minY - pad, width: 0, height: found.height + 2 * pad)
                var drawn = area
                drawn.size.width = right - drawn.minX
                guard drawn.intersects(rect) else { return }
                NSColor.labelColor.withAlphaComponent(block == .box ? 0.05 : 0.06).setFill()
                NSBezierPath(roundedRect: drawn, xRadius: block == .box ? 10 : 6, yRadius: block == .box ? 10 : 6)
                    .fill()
            case .rule:
                guard found.insetBy(dx: -left, dy: -4).intersects(rect) else { return }
                NSColor.separatorColor.setFill()
                NSRect(x: left, y: found.midY - 0.5, width: right - left, height: 1).fill()
            }
        }
        storage.enumerateAttribute(.folioQuote, in: whole) { value, range, _ in
            guard let depth = value as? Int, depth > 0 else { return }
            // A little past the text each way, so bars of neighbouring quotes join up.
            var found = box(range)
            found.origin.y -= 5
            found.size.height += 10
            guard found.intersects(rect.insetBy(dx: -left, dy: 0)) else { return }
            NSColor.tertiaryLabelColor.setFill()
            for level in 0..<depth {
                NSRect(x: left + CGFloat(level) * 18 + 4, y: found.minY, width: 3, height: found.height).fill()
            }
        }
        drawChangeHighlight()
        drawChanges(in: rect, left: left)
    }

    /// A faint band of the accent behind the lines of a run that is hovered, from its bar to the column's edge. An open
    /// run is shown by its bar alone.
    private func drawChangeHighlight() {
        guard let container = textContainer else { return }
        let right = textContainerOrigin.x + container.size.width - columnInset + 8
        for (run, bar) in changeBars() where run.range.length > 0 && run.id == hoveredChange {
            let band = NSRect(x: bar.minX - 8, y: bar.minY - 4, width: right - (bar.minX - 8), height: bar.height + 8)
            AnnotationStyle.band.setFill()
            NSBezierPath(roundedRect: band, xRadius: 6, yRadius: 6).fill()
        }
    }

    private static let barWidth: CGFloat = 2
    private static let openBarWidth: CGFloat = 3

    /// Where each run's bar is: down the lines of the run (their text, not the room under them for inline
    /// cards; lines side by side, a table's cells, and close together join up), or for a deletion that is
    /// not open the little wedge at the top of the line the text after the gap starts on.
    private func changeBars() -> [(run: PreviewChanges.Run, rect: NSRect)] {
        guard let storage = textStorage, let layoutManager, !changes.runs.isEmpty else { return [] }
        let origin = textContainerOrigin
        let x = origin.x + columnInset - 22
        var bars: [(run: PreviewChanges.Run, rect: NSRect)] = []
        for run in changes.runs where run.range.upperBound <= storage.length {
            if run.kind == .deleted, run.range.length == 0 {
                let atEnd = run.range.location >= storage.length
                let glyph = layoutManager.glyphIndexForCharacter(at: atEnd ? storage.length - 1 : run.range.location)
                let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                let y = (atEnd ? line.maxY : line.minY) + origin.y
                // A short dash across the bar's place, between the paragraphs.
                bars.append((run, NSRect(x: x - 3, y: y - 5, width: 8, height: 10)))
                continue
            }
            // One bar from the run's first line to its last, with no break at the gaps between its paragraphs.
            var bar: (top: CGFloat, bottom: CGFloat)?
            let glyphs = layoutManager.glyphRange(forCharacterRange: run.range, actualCharacterRange: nil)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                guard used.height > 0 else { return }
                bar = (min(bar?.top ?? used.minY, used.minY), max(bar?.bottom ?? used.maxY, used.maxY))
            }
            if let found = bar {
                bars.append(
                    (run, NSRect(x: x, y: found.top + origin.y, width: Self.barWidth, height: found.bottom - found.top))
                )
            }
        }
        return bars
    }

    /// The bars and dashes of `changes`, a little left of the column: quiet at rest, full when the run is hovered or
    /// open (then 3 pt), faded when something explains it.
    private func drawChanges(in rect: NSRect, left: CGFloat) {
        for (run, found) in changeBars() where found.insetBy(dx: -4, dy: -4).intersects(rect) {
            let open = openChanges.contains(run.id)
            let emphasis: AnnotationStyle.Emphasis =
                open || run.id == hoveredChange
                ? .strong
                : (run.state != .unreviewed ? .faded : .rest)
            AnnotationStyle.bar(run.kind, open ? .strong : emphasis).setFill()
            if run.kind == .deleted, run.range.length == 0 {
                NSBezierPath(
                    roundedRect: NSRect(x: found.minX, y: found.midY - 1, width: found.width, height: 2),
                    xRadius: 1,
                    yRadius: 1
                )
                .fill()
            } else {
                var bar = found
                if open {
                    bar.origin.x -= 1
                    bar.size.width = Self.openBarWidth
                }
                NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    /// Where a bar can be tapped: well beyond the bar itself, left to the edge of the column and at least
    /// a line tall.
    private func tapArea(of bar: NSRect) -> NSRect {
        let height = max(bar.height + 8, 24)
        return NSRect(x: bar.minX - 14, y: bar.midY - height / 2, width: bar.width + 14 + 10, height: height)
    }

    /// The run whose bar is at `point`, if any.
    private func changeBar(at point: NSPoint) -> PreviewChanges.Run? {
        changeBars().first { tapArea(of: $0.rect).contains(point) }?.run
    }

    /// A hand over the bars: they open and close a run.
    override func resetCursorRects() {
        super.resetCursorRects()
        for (_, found) in changeBars() { addCursorRect(tapArea(of: found), cursor: .pointingHand) }
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let index = TextSurface.character(at: point, in: self)
        onHover?(index)
        // A change's bar, or the text of one that is open.
        let over =
            changeBar(at: point)?.id
            ?? index.flatMap { index in
                changes.runs.first { openChanges.contains($0.id) && NSLocationInRange(index, $0.range) }?.id
            }
        if over != overChange {
            overChange = over
            onHoverChange?(over)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
        if overChange != nil {
            overChange = nil
            onHoverChange?(nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let run = changeBar(at: convert(event.locationInWindow, from: nil)) {
            onToggleChange?(run.id)
            return
        }
        onPointer?()
        super.mouseDown(with: event)
        // super tracked the drag to its end: a click that selected nothing is a click on a character.
        let selection = selectedRange()
        onClick?(selection.length == 0 ? selection.location : nil)
    }
}
