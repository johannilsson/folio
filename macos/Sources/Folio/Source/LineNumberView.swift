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
    var changes = LineChanges.none {
        didSet { if changes != oldValue { needsDisplay = true } }
    }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    /// The marks' width, and how far they are from the gutter's right edge (the text's inset is beyond it).
    private static let markWidth: CGFloat = 3
    private static let markInset: CGFloat = 2

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The line that holds character `index`, counted from 0.
    func line(at index: Int) -> Int { number(at: index) - 1 }

    /// The number of the line that holds character `index`, counted from 1.
    private func number(at index: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let origin = textView.textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor]
        let length = (textView.string as NSString).length

        func draw(_ number: Int, baseline: CGFloat) {
            let text = NSAttributedString(string: String(number), attributes: attributes)
            let size = text.size()
            text.draw(at: NSPoint(x: bounds.width - 8 - size.width, y: baseline - Self.font.ascender))
        }

        let inContainer = NSRect(x: 0, y: dirtyRect.minY - origin.y, width: container.size.width, height: dirtyRect.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: inContainer, in: container)
        let marks = !changes.changes.isEmpty
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, usedRect, _, glyphRange, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            let startsLine = characters.location == 0
                || (textView.string as NSString).character(at: characters.location - 1) == 0x0A
            // The text's own lines, not the room under them for inline cards.
            let used = NSRect(x: 0, y: usedRect.minY + origin.y, width: 0, height: usedRect.height)
            if marks { self.drawMarks(line: self.line(at: characters.location), startsLine: startsLine, top: used.minY, bottom: used.maxY) }
            guard startsLine else { return }
            let baseline = lineRect.minY + origin.y + layoutManager.location(forGlyphAt: glyphRange.location).y
            draw(self.number(at: characters.location), baseline: baseline)
        }
        // After a final newline there is one more, empty, line.
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty, extra.maxY + origin.y > dirtyRect.minY, extra.minY + origin.y < dirtyRect.maxY, length > 0 {
            if marks { drawMarks(line: lineStarts.count - 1, startsLine: true, top: extra.minY + origin.y, bottom: extra.maxY + origin.y) }
            draw(lineStarts.count, baseline: extra.minY + origin.y + (extra.height + Self.font.ascender) / 2)
        }
    }

    /// The marks of one line fragment of `line`, from `top` to `bottom`: its bar, and on its first fragment
    /// the wedge of lines taken out just before it. The last line also shows lines taken out after it.
    private func drawMarks(line: Int, startsLine: Bool, top: CGFloat, bottom: CGFloat) {
        let x = bounds.width - Self.markInset - Self.markWidth
        if let change = changes.change(onLine: line) {
            (change.kind == .added ? NSColor.systemGreen : NSColor.systemOrange).setFill()
            NSRect(x: x, y: top, width: Self.markWidth, height: bottom - top).fill()
        }
        func wedge(at y: CGFloat) {
            let size: CGFloat = 4
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x, y: y - size))
            path.line(to: NSPoint(x: x + Self.markWidth + size / 2, y: y))
            path.line(to: NSPoint(x: x, y: y + size))
            path.close()
            NSColor.systemRed.setFill()
            path.fill()
        }
        if startsLine, changes.deleted(before: line) { wedge(at: top) }
        if line == changes.lineCount - 1, changes.deleted(before: changes.lineCount) { wedge(at: bottom) }
    }
}
