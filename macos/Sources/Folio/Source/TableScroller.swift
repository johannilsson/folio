import AppKit
import FolioKit

/// The tables of the source scroll sideways, each on its own (`TableScroll`). A table's lines are laid out
/// as wide as they are and moved left by how far it is scrolled (`TableContainer`), so the caret, the
/// selection, a click and the marks follow without knowing.
final class TableScroller {
    /// The tables of the text (`MarkdownHighlighter.tables`).
    private(set) var tables: [NSRange] = []
    /// How far each table is scrolled, by where it starts.
    private var offsets: [Int: CGFloat] = [:]

    /// The text was styled again: its tables. One that is gone forgets how far it was scrolled.
    func setTables(_ new: [NSRange]) {
        tables = new
        let starts = Set(new.map(\.location))
        offsets = offsets.filter { starts.contains($0.key) }
    }

    /// A different file: every table starts unscrolled.
    func reset() {
        offsets = [:]
    }

    /// The text was edited: the tables move with it.
    func shift(_ map: (Int) -> Int) {
        offsets = Dictionary(offsets.map { (map($0.key), $0.value) }, uniquingKeysWith: max)
    }

    /// The table holding character `index`, or the caret at the end of its last row.
    func table(at index: Int) -> NSRange? {
        tables.first { NSLocationInRange(index, $0) || index == $0.upperBound }
    }

    func offset(of table: NSRange) -> CGFloat {
        offsets[table.location] ?? 0
    }

    /// How wide the widest row of `table` is.
    func naturalWidth(of table: NSRange, in storage: NSTextStorage) -> CGFloat {
        var widest: CGFloat = 0
        (storage.string as NSString).enumerateSubstrings(in: table, options: [.byLines, .substringNotRequired]) {
            _,
            line,
            _,
            _ in
            widest = max(widest, storage.attributedSubstring(from: line).size().width)
        }
        return ceil(widest)
    }

    /// Scrolls `table` to `offset`, as far as it can go, and lays it out again. Returns whether it moved.
    @MainActor
    @discardableResult
    func scroll(_ table: NSRange, to offset: CGFloat, in textView: NSTextView) -> Bool {
        guard let storage = textView.textStorage, let container = textView.textContainer else { return false }
        let new = TableScroll.clamped(
            offset,
            natural: naturalWidth(of: table, in: storage),
            visible: container.size.width
        )
        guard abs(new - self.offset(of: table)) > 0.1 else { return false }
        offsets[table.location] = new
        textView.layoutManager?.invalidateLayout(forCharacterRange: table, actualCharacterRange: nil)
        textView.needsDisplay = true
        return true
    }
}

/// The source's text container. A table's row is given room to run on past the edge, moved left by how far
/// its table is scrolled; the layout manager clips what it draws to the text (`SourceLayoutManager`). Asked
/// here, before the row is laid out, the end of the row is where it is: given after (the layout manager's
/// delegate), it would be at the edge the row was cut at.
final class TableContainer: NSTextContainer {
    weak var tables: TableScroller?

    /// Wider than any row: where a table's row may run to.
    private static let rowWidth: CGFloat = 100_000

    override var isSimpleRectangularTextContainer: Bool { false }

    override func lineFragmentRect(
        forProposedRect proposedRect: NSRect,
        at characterIndex: Int,
        writingDirection baseWritingDirection: NSWritingDirection,
        remaining remainingRect: UnsafeMutablePointer<NSRect>?
    ) -> NSRect {
        var rect = super.lineFragmentRect(
            forProposedRect: proposedRect,
            at: characterIndex,
            writingDirection: baseWritingDirection,
            remaining: remainingRect
        )
        guard let tables, let table = tables.tables.first(where: { NSLocationInRange(characterIndex, $0) }) else {
            return rect
        }
        rect.origin.x -= tables.offset(of: table)
        rect.size.width = Self.rowWidth
        return rect
    }
}
