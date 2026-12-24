import AppKit
import FolioKit

/// The numbers beside the source: one per line of the file (a wrapped line has its number once), and
/// right of them the lines changed since the last commit: a green bar for lines added, an orange one for
/// lines changed, and a red wedge where lines were taken out. Only the part that is on screen is drawn.
final class LineNumberView: NSView {
    weak var textView: SourceTextView?
    /// Where each line of the text starts (UTF-16 offsets), sorted.
    var lineStarts: [Int] = [0] {
        didSet { needsDisplay = true }
    }

    /// How the text differs from its last commit (`LineChanges`): what the marks show.
    var changes = LineChanges.empty {
        didSet { if changes != oldValue { needsDisplay = true } }
    }

    /// What explains each change (`PreviewChanges.Run.state`, by index): the bar of one that is explained is faded.
    var states: [ChangeState] = [] {
        didSet { if states != oldValue { needsDisplay = true } }
    }

    /// The changes (`LineChanges.changes`, by index) that are open: their bars are wider, and HEAD's lines have a "−".
    var openChanges: Set<Int> = [] {
        didSet { if openChanges != oldValue { needsDisplay = true } }
    }
    /// A change's bar was tapped: its index.
    var onToggleChange: ((Int) -> Void)?

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    /// The marks' width, and how far they are from the gutter's right edge (the text's inset is beyond it).
    private static let markWidth: CGFloat = 2
    private static let markInset: CGFloat = 3
    /// The wider bar of a change that is open, which grows to the left from the thin one.
    private static let openWidth: CGFloat = 3
    /// How far the numbers (and the "−" of HEAD's lines) end from the gutter's right edge: left of where an open
    /// change's wider bar reaches, so that the bar is never drawn over a digit.
    private static let numberInset: CGFloat = markInset + openWidth + 4

    override var isFlipped: Bool { true }

    /// Only the marks take the mouse: a tap on one opens its change. The numbers belong to nobody.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return changes.changes.isEmpty || local.x < bounds.width - 22 ? nil : self
    }

    /// A tap on a mark acts at once, even when the window is behind.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The mouse is over a change's bar (or HEAD's lines of one): the index of the change, nil when over none.
    var onHoverChange: ((Int?) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= bounds.width - 22, let textView, let layoutManager = textView.layoutManager,
            let container = textView.textContainer,
            !textView.string.isEmpty
        else {
            onHoverChange?(nil)
            return
        }
        if let frame = textView.removedFrames().first(where: { $0.contains(y: point.y) }) {
            onHoverChange?(frame.block.id)
            return
        }
        let index = layoutManager.characterIndex(
            for: NSPoint(x: 1, y: point.y - textView.textContainerOrigin.y),
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        let line = line(at: index)
        let hit =
            changes.change(onLine: line) ?? changes.changes.first { $0.kind == .deleted && $0.lines.lowerBound == line }
        onHoverChange?(hit.flatMap { changes.changes.firstIndex(of: $0) })
    }

    override func mouseExited(with event: NSEvent) { onHoverChange?(nil) }

    override func mouseDown(with event: NSEvent) {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer,
            !textView.string.isEmpty
        else { return }
        let pointY = convert(event.locationInWindow, from: nil).y
        // HEAD's lines of an open change are not text: a tap on them closes their change.
        if let frame = textView.removedFrames().first(where: { $0.contains(y: pointY) }) {
            onToggleChange?(frame.block.id)
            return
        }
        let y = pointY - textView.textContainerOrigin.y
        let index = layoutManager.characterIndex(
            for: NSPoint(x: 1, y: y),
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        let line = line(at: index)
        // The change on the line, or the one taken out just above it: a wedge is a thin target.
        let hit =
            changes.change(onLine: line) ?? changes.changes.first { $0.kind == .deleted && $0.lines.lowerBound == line }
        if let hit, let id = changes.changes.firstIndex(of: hit) { onToggleChange?(id) }
    }

    /// The line that holds character `index`, counted from 0.
    func line(at index: Int) -> Int { number(at: index) - 1 }

    /// The number of the line that holds character `index`, counted from 1.
    private func number(at index: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else {
            return
        }
        let origin = textView.textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let length = (textView.string as NSString).length

        func draw(_ number: Int, baseline: CGFloat) {
            let text = NSAttributedString(string: String(number), attributes: attributes)
            let size = text.size()
            text.draw(at: NSPoint(x: bounds.width - Self.numberInset - size.width, y: baseline - Self.font.ascender))
        }

        let inContainer = NSRect(
            x: 0,
            y: dirtyRect.minY - origin.y,
            width: container.size.width,
            height: dirtyRect.height
        )
        let glyphs = layoutManager.glyphRange(forBoundingRect: inContainer, in: container)
        let marks = !changes.changes.isEmpty
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, usedRect, _, glyphRange, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            // A block drawn as a picture: its first number, a "⋮" and its last, in the picture's room, with the bar of its changes.
            if let swap = textView.swapped.first(where: { NSLocationInRange(characters.location, $0.range) }) {
                if characters.location == swap.range.location {
                    self.drawSwapped(swap, top: lineRect.minY + origin.y, bottom: lineRect.maxY + origin.y, draw: draw)
                }
                return
            }
            let startsLine =
                characters.location == 0
                || (textView.string as NSString).character(at: characters.location - 1) == NSString.lineBreak
            // The text's own lines, not the room under them for inline cards.
            let used = NSRect(x: 0, y: usedRect.minY + origin.y, width: 0, height: usedRect.height)
            // What is drawn under the line (a suggestion's text that wraps past it) is part of the change's bar.
            let drawn = textView.room?.drawn[characters.upperBound - 1] ?? 0
            if marks {
                self.drawMarks(
                    line: self.line(at: characters.location),
                    startsLine: startsLine,
                    top: used.minY,
                    bottom: used.maxY,
                    barBottom: used.maxY + drawn
                )
            }
            guard startsLine else { return }
            let baseline = lineRect.minY + origin.y + layoutManager.location(forGlyphAt: glyphRange.location).y
            draw(self.number(at: characters.location), baseline: baseline)
        }
        // HEAD's lines of the changes that are open: a "−" for each, with the change's bar through them. The numbers
        // are never tinted: the change's block is in the text area.
        for frame in textView.removedFrames()
        where frame.top < dirtyRect.maxY && frame.top + frame.height > dirtyRect.minY {
            let minus = NSAttributedString(
                string: "−",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: AnnotationStyle.removed,
                ]
            )
            for line in frame.lines {
                minus.draw(
                    at: NSPoint(
                        x: bounds.width - Self.numberInset - minus.size().width,
                        y: line.y + (Self.font.ascender - 12 + 3)
                    )
                )
            }
            // Lines that were only taken out are a removal, red; lines that were changed, grey, as the change's bar.
            AnnotationStyle.bar(frame.block.kind, .strong).setFill()
            NSRect(
                x: bounds.width - Self.markInset - Self.openWidth,
                y: frame.top,
                width: Self.openWidth,
                height: frame.height
            ).fill()
        }
        // After a final newline there is one more, empty, line.
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty, extra.maxY + origin.y > dirtyRect.minY, extra.minY + origin.y < dirtyRect.maxY, length > 0 {
            if marks {
                drawMarks(
                    line: lineStarts.count - 1,
                    startsLine: true,
                    top: extra.minY + origin.y,
                    bottom: extra.maxY + origin.y
                )
            }
            draw(lineStarts.count, baseline: extra.minY + origin.y + (extra.height + Self.font.ascender) / 2)
        }
    }

    /// The numbers of a block that is a picture, from `top` to `bottom`: the first line's, a "⋮" and the last line's (one
    /// number for one line). `draw` puts a number on a baseline. The bar is of the first of its lines that changed.
    private func drawSwapped(
        _ swap: SourceTextView.Swapped,
        top: CGFloat,
        bottom: CGFloat,
        draw: (Int, CGFloat) -> Void
    ) {
        let first = line(at: swap.range.location)
        let last = line(at: max(swap.range.location, swap.range.upperBound - 1))
        let step: CGFloat = 13
        let baseline = top + SourcePictures.Fit.margin + Self.font.ascender
        draw(first + 1, baseline)
        if last > first {
            if last > first + 1 {
                let dots = NSAttributedString(
                    string: "⋮",
                    attributes: [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor]
                )
                dots.draw(
                    at: NSPoint(
                        x: bounds.width - Self.numberInset - dots.size().width,
                        y: baseline + step - Self.font.ascender
                    )
                )
            }
            draw(last + 1, baseline + 2 * step)
        }
        if !changes.changes.isEmpty {
            let changed = (first...last).first { changes.change(onLine: $0) != nil } ?? first
            drawMarks(line: changed, startsLine: true, top: top, bottom: bottom)
        }
    }

    /// The marks of one line fragment of `line`, from `top` to `bottom`: its bar, and on its first fragment
    /// the wedge of lines taken out just before it. The last line also shows lines taken out after it.
    private func drawMarks(line: Int, startsLine: Bool, top: CGFloat, bottom: CGFloat, barBottom: CGFloat? = nil) {
        let x = bounds.width - Self.markInset - Self.markWidth
        if let change = changes.change(onLine: line) {
            let index = changes.changes.firstIndex(of: change)
            // An open change's bar is wider.
            let open = index.map(openChanges.contains) ?? false
            // One that is explained (an accepted suggestion, or kept) is faded until it is opened.
            let explained = index.map { states.indices.contains($0) && states[$0] != .unreviewed } ?? false
            let hovered = index != nil && textView?.hoveredId == index
            AnnotationStyle.bar(change.kind, open || hovered ? .strong : (explained ? .faded : .rest)).setFill()
            // A 1 pt gap where one run ends and the next starts, so that two runs read as two.
            let gapTop: CGFloat = changes.change(onLine: line - 1).map { $0 != change } == true ? 1 : 0
            let gapBottom: CGFloat = changes.change(onLine: line + 1).map { $0 != change } == true ? 1 : 0
            // Square pieces: a run is drawn a line at a time, and round ends would leave a notch between the lines.
            NSRect(
                x: open ? bounds.width - Self.markInset - Self.openWidth : x,
                y: top + gapTop,
                width: open ? Self.openWidth : Self.markWidth,
                height: (barBottom ?? bottom) - top - gapTop - gapBottom
            ).fill()
        }
        // A short dash across the bar's place where lines were taken out.
        func wedge(at y: CGFloat) {
            AnnotationStyle.bar(.deleted).setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 4, y: y - 1, width: 6, height: 2), xRadius: 1, yRadius: 1).fill()
        }
        // The dash is where lines were taken out; once they are open, their red bar says it.
        func shown(before line: Int) -> Bool {
            changes.deleted(before: line)
                && !changes.changes.indices.contains {
                    changes.changes[$0].kind == .deleted && changes.changes[$0].lines.lowerBound == line
                        && openChanges.contains($0)
                }
        }
        if startsLine, shown(before: line) { wedge(at: top) }
        if line == changes.lineCount - 1, shown(before: changes.lineCount) { wedge(at: bottom) }
    }
}
