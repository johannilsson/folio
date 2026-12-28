import AppKit
import FolioKit

/// A layout manager that draws the unfocused selection in the theme's accent (`AnnotationStyle.textBackground`).
final class SourceLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>,
        count rectCount: Int,
        forCharacterRange charRange: NSRange,
        color: NSColor
    ) {
        let color = AnnotationStyle.textBackground(color)
        color.setFill()
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
    }

    /// The lines drawn as a picture (`SourceTextView.swapped`): they are in the text and are not drawn.
    var hidden: [NSRange] = []

    // What is drawn keeps to the text: a table scrolled sideways (`TableScroller`) is cut at its edges.
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        clipped(at: origin) {
            for glyphs in shown(glyphsToShow) { super.drawGlyphs(forGlyphRange: glyphs, at: origin) }
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        clipped(at: origin) {
            for glyphs in shown(glyphsToShow) { super.drawBackground(forGlyphRange: glyphs, at: origin) }
        }
    }

    /// `glyphs` without those of the hidden lines.
    private func shown(_ glyphs: NSRange) -> [NSRange] {
        var pieces = [glyphs]
        for range in hidden {
            let cut = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            pieces = pieces.flatMap { piece -> [NSRange] in
                let overlap = NSIntersectionRange(piece, cut)
                guard overlap.length > 0 else { return [piece] }
                return [
                    NSRange(location: piece.location, length: overlap.location - piece.location),
                    NSRange(location: overlap.upperBound, length: piece.upperBound - overlap.upperBound),
                ].filter { $0.length > 0 }
            }
        }
        return pieces
    }

    private func clipped(at origin: NSPoint, _ draw: () -> Void) {
        guard let container = textContainers.first else { return draw() }
        NSGraphicsContext.saveGraphicsState()
        NSRect(
            x: origin.x,
            y: -.greatestFiniteMagnitude / 2,
            width: container.size.width,
            height: .greatestFiniteMagnitude
        ).clip()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The markdown source as an `NSTextView`. It is not in a scroll view of its own: the window's
/// `EditorScrollView` scrolls it with the comments pane beside it, so it is as tall as its text
/// (`SourceEditorView` sets the height) and its layout is whole-document (TextKit 1), which is
/// what the anchors, the line numbers and that height need.
final class SourceTextView: NSTextView {
    /// The mouse was pressed in the text, before the text view acts on it.
    var onPointer: (() -> Void)?
    /// The mouse was released: the character index under the caret, for a click that selected nothing.
    var onClick: ((Int?) -> Void)?
    /// The mouse moved over the text: the character under it, nil when it is not on a character.
    var onHover: ((Int?) -> Void)?
    /// A ⌘-click on a link in the text (`SourceLinks`), to follow it.
    var onLink: ((URL) -> Void)?
    /// A key press to offer the annotation shortcuts first. Returns whether it was used.
    var keyHandler: ((NSEvent) -> Bool)?

    /// The undo history of the source. The window has none of its own (the document has none on
    /// purpose), so the text view brings one; annotation actions taken while the source shows are
    /// registered in it too, so Undo goes back through typing and those actions in order.
    let history = UndoManager()
    override var undoManager: UndoManager? { history }

    /// Where a suggestion would be inserted (zero-width annotations): a marker is drawn there.
    var insertPoints: [Int] = [] {
        didSet { if insertPoints != oldValue { needsDisplay = true } }
    }

    /// The text a replace or insert would put in, and where: drawn in green after that point, over
    /// the text that follows on the line, without being part of the file.
    struct Suggestion {
        let at: Int
        let text: String
        /// Its annotation is in focus or under the mouse: its green is deeper.
        let strong: Bool
        /// It takes the place of nothing, and is underlined.
        let insert: Bool
    }

    var suggestions: [Suggestion] = [] {
        didSet { needsDisplay = true }
    }

    /// What HEAD had where an open change is (`SourceEditorView.openChanges`): its lines, drawn struck through between
    /// the lines of the file, in room left for them. They are not part of the file: nothing selects or edits them.
    struct RemovedBlock: Equatable {
        /// Which change it is (`LineChanges.changes`, by index), and whether its lines were only taken out.
        let id: Int
        let kind: LineChange.Kind
        /// The last character of the line before them: the room is left after that line.
        let after: Int
        /// HEAD's lines of the change that have text.
        let lines: [String]
    }

    /// HEAD's words taken out inside a line of an open change: drawn struck through just before character `at`, in
    /// the space `SourceEditorView` leaves there (extra advance after the character before them).
    struct RemovedWords: Equatable {
        /// Which change it is, as `RemovedBlock.id`.
        let id: Int
        let at: Int
        let text: String
    }

    /// For how long each change that is opening has been opening (absent: it is open): the room for HEAD's lines and
    /// words grows, they fade in, and their strike inks in (`ChangeOpening`; `SourceEditorView` moves it, on the
    /// window's clock).
    var openFor: [Int: TimeInterval] = [:] {
        didSet { if openFor != oldValue { needsDisplay = true } }
    }
    private func opened(_ id: Int) -> CGFloat { openFor[id].map { CGFloat(ChangeOpening.room($0)) } ?? 1 }
    private func visible(_ id: Int) -> CGFloat { openFor[id].map { CGFloat(ChangeOpening.words($0)) } ?? 1 }
    private func arrived(_ id: Int) -> CGFloat { openFor[id].map { CGFloat(ChangeOpening.added($0)) } ?? 1 }
    private func struck(_ id: Int) -> CGFloat { openFor[id].map { CGFloat(ChangeOpening.strike($0)) } ?? 1 }

    var removedWords: [RemovedWords] = [] {
        didSet { if removedWords != oldValue { needsDisplay = true } }
    }

    /// A change that is open: its lines (without the line break) are inside one block, with HEAD's lines above them.
    struct OpenRun: Equatable {
        let id: Int
        let kind: LineChange.Kind
        let range: NSRange
    }

    var openRuns: [OpenRun] = [] {
        didSet { if openRuns != oldValue { needsDisplay = true } }
    }

    /// The change under the mouse (its bar, its lines or its card): its block is stronger, and one that is not open
    /// gets one over its `hoveredRange`, of the colour of its `hoveredKind`.
    var hoveredId: Int? {
        didSet { if hoveredId != oldValue { needsDisplay = true } }
    }
    var hoveredRange: NSRange? {
        didSet { if hoveredRange != oldValue { needsDisplay = true } }
    }
    var hoveredKind = LineChange.Kind.changed

    /// A diagram or an image drawn in place of the lines that write it (`SourcePictures`) while the caret is not in
    /// them. The lines stay in the text, with no room and no ink; the first line's room is the picture's.
    struct Swapped: Equatable {
        let range: NSRange
        let image: NSImage
        let fit: SourcePictures.Fit
        let diagram: Bool
        let caption: String
        /// What the hint on hover says it is.
        let label: String
    }

    /// The picture the pointer is over: it shows a hint that its source is one click away.
    private var hoveredSwap: Int? {
        didSet { if hoveredSwap != oldValue { needsDisplay = true } }
    }

    private func swapUnder(_ point: NSPoint) -> Int? {
        guard let layoutManager else { return nil }
        let origin = textContainerOrigin
        return swapped.firstIndex { swap in
            let slot = layoutManager.lineFragmentRect(
                forGlyphAt: layoutManager.glyphIndexForCharacter(at: swap.range.location),
                effectiveRange: nil
            )
            return point.y >= slot.minY + origin.y && point.y < slot.maxY + origin.y
        }
    }

    /// The hint over a picture: the code mark and what it is, at the top right of its frame (or of an image), over a
    /// background of the text's, so that it reads over any picture.
    private func drawHint(_ label: String, in area: NSRect) {
        let text = NSAttributedString(
            string: "‹› \(label)",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        )
        let size = text.size()
        let chip = NSRect(x: area.maxX - size.width - 16 - 6, y: area.minY + 6, width: size.width + 16, height: 20)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        AppConfig.color(\.background).setFill()
        NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6).fill()
        NSGraphicsContext.restoreGraphicsState()
        text.draw(at: NSPoint(x: chip.minX + 8, y: chip.midY - size.height / 2))
    }

    var swapped: [Swapped] = [] {
        didSet {
            guard swapped != oldValue else { return }
            (layoutManager as? SourceLayoutManager)?.hidden = swapped.map(\.range)
            hoveredSwap = nil
            needsDisplay = true
        }
    }

    /// The words an open change has that are new, in the file's UTF-16 offsets: underlined in green.
    var addedWords: [(id: Int, range: NSRange)] = [] {
        didSet { needsDisplay = true }
    }

    /// A little room between HEAD's struck words and what follows them.
    private static let ghostPadding: CGFloat = 4

    /// The space to leave for `text` drawn as HEAD's struck words, with a little room after it.
    func ghostWidth(_ text: String) -> CGFloat {
        ceil(removedText(text).size().width) + Self.ghostPadding
    }

    /// HEAD's lines of an open change were clicked: the change's index, to close it.
    var onToggleChange: ((Int) -> Void)?

    var removedBlocks: [RemovedBlock] = [] {
        didSet { if removedBlocks != oldValue { needsDisplay = true } }
    }

    /// The room after lines for inline cards (`SourceEditorView`'s): what is drawn for a line stays out of it.
    var room: InlineRoom?
    /// The tables, scrolled sideways (`SourceEditorView`'s).
    var tables: TableScroller? {
        didSet { (textContainer as? TableContainer)?.tables = tables }
    }
    /// The table a sideways scroll is moving: a gesture keeps the direction it started in.
    private var scrollingTable: NSRange?

    init() {
        let container = TableContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        let storage = NSTextStorage()
        let layout = SourceLayoutManager()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        allowsUndo = true
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        font = TextZoom.scaled(MarkdownHighlighter.regular, by: AppConfig.textZoom)
        textColor = .labelColor
        insertionPointColor = .labelColor
        selectedTextAttributes = [.backgroundColor: AnnotationStyle.selection]
        // The file is markdown and code: nothing may be changed as it is typed.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        usesFindBar = false
        setAccessibilityIdentifier("source-editor")
        typingAttributes = MarkdownHighlighter.typingAttributes(zoom: AppConfig.textZoom)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The text starts at the inset, always. A table scrolled sideways has rows that start left of the
    /// container (`TableContainer`), and the text view would move the whole text right to bring them back.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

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

    // MARK: keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The window's menu would take ⌘B; here it is bold.
        if event.type == .keyDown,
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command],
            window?.firstResponder === self
        {
            switch event.charactersIgnoringModifiers {
            case "b":
                toggleMarker("**")
                return true
            case "i":
                toggleMarker("*")
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    /// Wraps the selection in `marker` (`**` for bold), or unwraps it when it is already
    /// surrounded by it. With nothing selected, inserts a pair and puts the caret between.
    func toggleMarker(_ marker: String) {
        let text = string as NSString
        let selection = selectedRange()
        let width = (marker as NSString).length
        undoManager?.beginUndoGrouping()
        defer { undoManager?.endUndoGrouping() }

        if selection.length == 0 {
            insertText(marker + marker, replacementRange: selection)
            setSelectedRange(NSRange(location: selection.location + width, length: 0))
            return
        }
        let beforeRange = NSRange(location: selection.location - width, length: width)
        let afterRange = NSRange(location: selection.upperBound, length: width)
        if beforeRange.location >= 0, afterRange.upperBound <= text.length,
            text.substring(with: beforeRange) == marker, text.substring(with: afterRange) == marker
        {
            // Unwrap: the later edit first, so the earlier range stays where it is.
            insertText("", replacementRange: afterRange)
            insertText("", replacementRange: beforeRange)
            setSelectedRange(NSRange(location: selection.location - width, length: selection.length))
            return
        }
        insertText(marker, replacementRange: NSRange(location: selection.upperBound, length: 0))
        insertText(marker, replacementRange: NSRange(location: selection.location, length: 0))
        setSelectedRange(NSRange(location: selection.location + width, length: selection.length))
    }

    // MARK: mouse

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
        hoveredSwap = swapUnder(convert(event.locationInWindow, from: nil))
        onHover?(TextSurface.character(at: convert(event.locationInWindow, from: nil), in: self))
        if event.modifierFlags.contains(.command), link(at: event.locationInWindow) != nil {
            NSCursor.pointingHand.set()
        }
    }

    /// ⌘ pressed or let go with the mouse resting on the text: the pointer is a hand over a link while it is held.
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window, window.contentView?.hitTest(window.mouseLocationOutsideOfEventStream) === self else { return }
        let point = window.mouseLocationOutsideOfEventStream
        (event.modifierFlags.contains(.command) && link(at: point) != nil ? NSCursor.pointingHand : NSCursor.iBeam)
            .set()
    }

    /// The link a ⌘-click at `point` (in the window) would follow; none when nothing takes the click.
    private func link(at point: NSPoint) -> URL? {
        guard onLink != nil, let index = TextSurface.character(at: convert(point, from: nil), in: self) else {
            return nil
        }
        return SourceLinks.link(at: index, in: string)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredSwap = nil
        onHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        // ⌘-click on a link follows it instead of putting the caret there.
        if event.modifierFlags.contains(.command), let url = link(at: event.locationInWindow) {
            onLink?(url)
            return
        }
        // A click on HEAD's lines of an open change closes it: they are not text to put the caret in.
        let point = convert(event.locationInWindow, from: nil)
        if let frame = removedFrames().first(where: { $0.contains(y: point.y) }) {
            onToggleChange?(frame.block.id)
            return
        }
        onPointer?()
        super.mouseDown(with: event)
        // super tracked the drag to its end: a click that selected nothing is a click on a character.
        let selection = selectedRange()
        onClick?(selection.length == 0 ? selection.location : nil)
    }

    // MARK: tables

    /// A sideways scroll over a table wider than the text scrolls the table; any other goes to the window.
    override func scrollWheel(with event: NSEvent) {
        // A gesture's direction is chosen when it starts, and its momentum follows it; a mouse wheel's each time.
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            scrollingTable = nil
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
                scrollingTable = tables?.table(at: index)
            }
        }
        guard let tables, let table = scrollingTable else { return super.scrollWheel(with: event) }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10
        tables.scroll(table, to: tables.offset(of: table) - delta, in: self)
    }

    /// The caret moved into a table past its edge: the table scrolls to show it.
    private func revealCaretInTable() {
        let selection = selectedRange()
        guard selection.length == 0, let tables, let layoutManager, let storage = textStorage,
            let container = textContainer,
            selection.location < storage.length, let table = tables.table(at: selection.location)
        else { return }
        // The caret's place in its row, as if unscrolled: the row's fragment is what is moved.
        let x = layoutManager.location(forGlyphAt: layoutManager.glyphIndexForCharacter(at: selection.location)).x
        let offset = TableScroll.revealing(
            x,
            from: tables.offset(of: table),
            natural: tables.naturalWidth(of: table, in: storage),
            visible: container.size.width
        )
        tables.scroll(table, to: offset, in: self)
    }

    /// A thin bar under each table wider than the text, showing which part of it is in view.
    private func drawTableBars(in dirtyRect: NSRect) {
        guard let tables, let layoutManager, let storage = textStorage, let container = textContainer else { return }
        let origin = textContainerOrigin
        for table in tables.tables {
            let last = layoutManager.glyphIndexForCharacter(at: max(table.location, table.upperBound - 1))
            let row = layoutManager.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
            let y = row.maxY + origin.y + 2
            guard y > dirtyRect.minY - 4, y < dirtyRect.maxY + 4,
                let thumb = TableScroll.thumb(
                    offset: tables.offset(of: table),
                    natural: tables.naturalWidth(of: table, in: storage),
                    visible: container.size.width
                )
            else { continue }
            let width = container.size.width
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: origin.x, y: y, width: width, height: 3), xRadius: 1.5, yRadius: 1.5)
                .fill()
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: origin.x + thumb.start * width, y: y, width: thumb.width * width, height: 3),
                xRadius: 1.5,
                yRadius: 1.5
            ).fill()
        }
    }

    // MARK: drawing

    /// The line holding `glyph`, without the room left after it for inline cards: what is drawn for the
    /// line stays on it rather than running on under the cards.
    private func textLine(forGlyphAt glyph: Int) -> NSRect {
        guard let layoutManager else { return .zero }
        return room?.line(forGlyphAt: glyph, in: layoutManager)
            ?? layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    /// A suggestion's text laid out as the source's own: from its point to the right edge, then wrapping
    /// to the left edge on the lines under it, with its baseline on its line's.
    private struct Laid {
        let storage: NSTextStorage  // held here: its layout manager does not keep it
        let layoutManager: NSLayoutManager
        let origin: NSPoint  // where the laid-out text's top left goes, in the text view's coordinates
        let lines: [NSRect]  // each of its lines, in the text view's coordinates
        let end: Int  // the last character of the source line it starts on
        let past: CGFloat  // how far it runs on below that line
    }

    private func laid(_ suggestion: Suggestion) -> Laid? {
        guard let layoutManager, let textContainer, !string.isEmpty, suggestion.at <= string.utf16.count else {
            return nil
        }
        let index = min(suggestion.at, string.utf16.count - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        var glyphs = NSRange()
        _ = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        let line = textLine(forGlyphAt: glyph)
        var x = layoutManager.location(forGlyphAt: glyph).x
        if suggestion.at >= string.utf16.count {
            x =
                layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).maxX
                - line.minX
        }
        let paragraph = TextZoom.scaled(MarkdownHighlighter.paragraph, by: AppConfig.textZoom).with {
            $0.firstLineHeadIndent = x
        }
        // In the green of an addition, slightly heavier than the text; an insert is underlined too.
        let base = font ?? NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont(
                descriptor: base.fontDescriptor.addingAttributes([
                    .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.semibold]
                ]),
                size: base.pointSize
            ) ?? base,
            .foregroundColor: AnnotationStyle.added, .paragraphStyle: paragraph,
        ]
        if suggestion.insert {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            attributes[.underlineColor] = AnnotationStyle.added
        }
        let storage = NSTextStorage(
            string: suggestion.text.replacingOccurrences(of: "\n", with: " "),
            attributes: attributes
        )
        let own = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: line.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(own)
        own.addTextContainer(container)
        own.ensureLayout(for: container)
        guard own.numberOfGlyphs > 0 else { return nil }
        // Its first baseline on the line's, whatever the line's font.
        let top = line.minY + layoutManager.location(forGlyphAt: glyph).y - own.location(forGlyphAt: 0).y
        let origin = NSPoint(x: line.minX + textContainerOrigin.x, y: top + textContainerOrigin.y)
        var lines: [NSRect] = []
        let ownGlyphs = NSRange(location: 0, length: own.numberOfGlyphs)
        own.enumerateLineFragments(forGlyphRange: ownGlyphs) { _, used, _, range, _ in
            let start = lines.isEmpty ? x : 0
            let width = own.boundingRect(forGlyphRange: range, in: container).maxX - start
            lines.append(
                NSRect(x: origin.x + start - 2, y: origin.y + used.minY, width: width + 4, height: used.height)
            )
        }
        let end = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).upperBound - 1
        let past = max(0, top + own.usedRect(for: container).maxY - line.maxY)
        return Laid(storage: storage, layoutManager: own, origin: origin, lines: lines, end: end, past: past)
    }

    /// Where a suggestion's text is drawn, in the text view's coordinates: after its point, on its line and
    /// the lines it wraps onto.
    func box(for suggestion: Suggestion) -> NSRect? {
        laid(suggestion)?.lines.reduce(NSRect.null) { $0.union($1) }
    }

    /// The room each source line needs under it, by the line's last character: for the suggestion text that wraps
    /// past it, and for HEAD's lines of a change that is open, which are drawn between it and the next.
    func drawnRoom() -> [Int: CGFloat] {
        var room: [Int: CGFloat] = [:]
        for suggestion in suggestions {
            // Less than half a point is rounding, not a line of its own.
            guard let laid = laid(suggestion), laid.past > 0.5 else { continue }
            room[laid.end] = max(room[laid.end] ?? 0, laid.past)
        }
        for block in removedBlocks {
            room[block.after, default: 0] += removedHeights(of: block).reduce(0, +) * opened(block.id)
        }
        return room
    }

    // MARK: HEAD's lines of an open change

    /// `strike` is how much of the red strike is drawn (it inks in while a change opens): its strength.
    private func removedText(_ line: String, strike: CGFloat = 1) -> NSAttributedString {
        let paragraph = TextZoom.scaled(MarkdownHighlighter.paragraph, by: AppConfig.textZoom)
        return NSAttributedString(
            string: line,
            attributes: [
                .font: font ?? NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.5),
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: AnnotationStyle.removed.withAlphaComponent(0.75 * strike),
                .paragraphStyle: paragraph,
            ]
        )
    }

    /// How tall each of the block's lines is, wrapped at the width of the text.
    private func removedHeights(of block: RemovedBlock) -> [CGFloat] {
        let width = max(100, textContainer?.size.width ?? 600)
        return block.lines.map { line in
            ceil(
                removedText(line).boundingRect(
                    with: NSSize(width: width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin]
                ).height
            )
        }
    }

    /// Where a block is, in the text view's coordinates: the room after its line.
    struct RemovedFrame {
        /// One of HEAD's lines, drawn at `y`.
        struct Line {
            let text: NSAttributedString
            let y: CGFloat
            let height: CGFloat
        }

        let block: RemovedBlock
        let top: CGFloat
        let height: CGFloat
        let lines: [Line]

        func contains(y: CGFloat) -> Bool { y >= top && y < top + height }
    }

    func removedFrames() -> [RemovedFrame] {
        guard let layoutManager, !string.isEmpty else { return [] }
        let origin = textContainerOrigin
        return removedBlocks.compactMap { block in
            guard block.after < string.utf16.count else { return nil }
            let heights = removedHeights(of: block)
            // While it opens the room is only part of the lines' height, which are drawn cut off by it.
            let total = heights.reduce(0, +) * opened(block.id)
            let glyph = layoutManager.glyphIndexForCharacter(at: block.after)
            // The room is at the end of the line's fragment: after any room for a suggestion's text.
            let bottom = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).maxY + origin.y
            var y = bottom - total
            var lines: [RemovedFrame.Line] = []
            for (line, height) in zip(block.lines, heights) {
                lines.append(.init(text: removedText(line, strike: struck(block.id)), y: y, height: height))
                y += height
            }
            return RemovedFrame(block: block, top: bottom - total, height: total, lines: lines)
        }
    }

    /// The tint and the struck lines of each block, and a green underline under the words that are new.
    private func drawChanges(in rect: NSRect) {
        guard let layoutManager, let container = textContainer else { return }
        drawHoveredChange(in: rect, layoutManager, container)
        drawRemovedLines(in: rect, container)
        underlineAddedWords(layoutManager, container)
        drawRemovedWords(in: rect, layoutManager, container)
    }

    /// The change under the mouse is one faint block inside the text area: the gutter and its numbers are never tinted.
    private func drawHoveredChange(in rect: NSRect, _ layoutManager: NSLayoutManager, _ container: NSTextContainer) {
        let origin = textContainerOrigin
        func block(top: CGFloat, bottom: CGFloat) {
            let box = NSRect(x: origin.x - 6, y: top - 2, width: container.size.width + 12, height: bottom - top + 4)
            guard box.intersects(rect) else { return }
            AnnotationStyle.band.setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        }
        func lines(of range: NSRange) -> (top: CGFloat, bottom: CGFloat)? {
            guard range.length > 0, range.upperBound <= string.utf16.count else { return nil }
            let found = layoutManager.boundingRect(
                forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                in: container
            )
            return (found.minY + origin.y, found.maxY + origin.y)
        }
        // A change that is not open, under the mouse: its lines. An open one is shown by its bar in the gutter alone.
        if let id = hoveredId, !openRuns.contains(where: { $0.id == id }), let range = hoveredRange,
            let own = lines(of: range)
        {
            block(top: own.top, bottom: own.bottom)
        }
    }

    /// The lines that are gone, in the room made for them.
    private func drawRemovedLines(in rect: NSRect, _ container: NSTextContainer) {
        let origin = textContainerOrigin
        for frame in removedFrames()
        where NSRect(x: 0, y: frame.top, width: bounds.width, height: frame.height).intersects(rect) {
            // While it opens, the lines come out of the room as it grows, fading in.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: 0, y: frame.top, width: bounds.width, height: frame.height)).addClip()
            NSGraphicsContext.current?.cgContext.setAlpha(visible(frame.block.id))
            for line in frame.lines {
                line.text.draw(
                    with: NSRect(
                        x: origin.x + container.lineFragmentPadding,
                        y: line.y,
                        width: container.size.width,
                        height: line.height
                    ),
                    options: [.usesLineFragmentOrigin]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func underlineAddedWords(_ layoutManager: NSLayoutManager, _ container: NSTextContainer) {
        let origin = textContainerOrigin
        let characters = string as NSString
        for (id, added) in addedWords where added.upperBound <= string.utf16.count && added.length > 0 {
            // The new words take their green last, once the strike through the old ones has begun to land.
            // A hairline at half strength, as the design has it: the green of the words does the talking.
            AnnotationStyle.added.withAlphaComponent(0.5 * arrived(id)).setFill()
            let glyphs = layoutManager.glyphRange(forCharacterRange: added, actualCharacterRange: nil)
            // One underline for each line the words are on, from the first of them to the last, not under the blank
            // space where a line wraps.
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, fragment, _ in
                let part = characters.trimmingBlanks(
                    layoutManager.characterRange(
                        forGlyphRange: NSIntersectionRange(fragment, glyphs),
                        actualGlyphRange: nil
                    )
                )
                guard part.length > 0 else { return }
                let box = layoutManager.boundingRect(
                    forGlyphRange: layoutManager.glyphRange(forCharacterRange: part, actualCharacterRange: nil),
                    in: container
                )
                NSRect(x: box.minX + origin.x, y: box.maxY + origin.y - 2.5, width: box.width, height: 1).fill()
            }
        }
    }

    /// HEAD's words inside a line, in the space left after the character before them.
    private func drawRemovedWords(in rect: NSRect, _ layoutManager: NSLayoutManager, _ container: NSTextContainer) {
        let origin = textContainerOrigin
        for words in removedWords where words.at > 0 && words.at <= string.utf16.count {
            let before = layoutManager.glyphIndexForCharacter(at: words.at - 1)
            let line = layoutManager.lineFragmentRect(forGlyphAt: before, effectiveRange: nil)
            // The words keep their room from the start: they come into view where they are, and the text does not
            // slide.
            let gap = ghostWidth(words.text)
            let width = gap - Self.ghostPadding
            // The gap ends where the next character starts; at the end of the text, where the last one does.
            let glyph = NSRange(location: before, length: 1)
            var end = layoutManager.boundingRect(forGlyphRange: glyph, in: container).maxX
            if words.at < string.utf16.count {
                let next = layoutManager.glyphIndexForCharacter(at: words.at)
                if layoutManager.lineFragmentRect(forGlyphAt: next, effectiveRange: nil) == line {
                    end = layoutManager.location(forGlyphAt: next).x + line.minX
                }
            }
            let text = removedText(words.text, strike: struck(words.id))
            let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            let top = line.minY + origin.y
            let character = layoutManager.characterRange(forGlyphRange: glyph, actualGlyphRange: nil).upperBound - 1
            let height = line.height - (room?.drawn[character] ?? 0)
            let band = NSRect(x: origin.x + end - gap - 1, y: top, width: width + 2, height: height)
            guard band.intersects(rect) else { continue }
            AnnotationStyle.removed.withAlphaComponent(0.1 * visible(words.id)).setFill()
            band.fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: band).addClip()
            NSGraphicsContext.current?.cgContext.setAlpha(visible(words.id))
            text.draw(
                at: NSPoint(
                    x: origin.x + end - gap,
                    y: top + layoutManager.location(forGlyphAt: before).y - (font?.ascender ?? 0)
                )
            )
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A soft band behind the line the caret is on, and a marker where a suggestion would insert text.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawChanges(in: rect)
        guard let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let selection = selectedRange()
        if selection.length == 0, window?.firstResponder === self, !string.isEmpty || selection.location == 0 {
            let glyph = layoutManager.glyphIndexForCharacter(
                at: min(selection.location, max(0, string.utf16.count - 1))
            )
            var line = textLine(forGlyphAt: glyph)
            if selection.location >= string.utf16.count, string.hasSuffix("\n") {
                line = layoutManager.extraLineFragmentRect
            } else if !string.isEmpty {
                // A line of the file that wraps is one row: the band covers every row of it, not only the one with the
                // caret.
                let paragraph = (string as NSString).paragraphRange(
                    for: NSRange(location: min(selection.location, string.utf16.count - 1), length: 0)
                )
                var span = line
                layoutManager.enumerateLineFragments(
                    forGlyphRange: layoutManager.glyphRange(forCharacterRange: paragraph, actualCharacterRange: nil)
                ) { _, _, _, glyphs, _ in
                    span = span.union(self.textLine(forGlyphAt: glyphs.location))
                }
                line = span
            }
            if !line.isEmpty {
                // The same edges as a change's block, inside the text area: clear of the gutter and of the comments
                // pane.
                AnnotationStyle.accent.withAlphaComponent(0.08).setFill()
                let band = NSRect(
                    x: origin.x - 6,
                    y: line.minY + origin.y,
                    width: textContainer.size.width + 12,
                    height: line.height
                )
                if band.intersects(rect) { NSBezierPath(roundedRect: band, xRadius: 4, yRadius: 4).fill() }
            }
        }
        for point in insertPoints where point <= string.utf16.count && !string.isEmpty {
            let index = min(point, string.utf16.count - 1)
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let line = textLine(forGlyphAt: glyph)
            var x = layoutManager.location(forGlyphAt: glyph).x + line.minX + origin.x
            if point >= string.utf16.count {
                x =
                    layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
                    .maxX + origin.x
            }
            AnnotationStyle.added.setFill()
            NSRect(x: x - 1, y: line.minY + origin.y + 3, width: 2, height: line.height - 6).fill()
        }
    }

    /// Each swapped block's picture, in the room its first line has: a diagram centred in a frame, an image at the left
    /// with its alt text under it.
    private func drawSwapped(in dirtyRect: NSRect) {
        guard let layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let left = origin.x + container.lineFragmentPadding
        let width = container.size.width - 2 * container.lineFragmentPadding
        for (index, swap) in swapped.enumerated() {
            let slot = layoutManager.lineFragmentRect(
                forGlyphAt: layoutManager.glyphIndexForCharacter(at: swap.range.location),
                effectiveRange: nil
            )
            let top = slot.minY + origin.y + SourcePictures.Fit.margin
            guard slot.height > 0, top < dirtyRect.maxY, slot.maxY + origin.y > dirtyRect.minY else { continue }
            var picture = NSRect(origin: .zero, size: swap.fit.size)
            var hint = NSRect.zero
            if swap.diagram {
                let frame = NSRect(
                    x: left,
                    y: top,
                    width: width,
                    height: swap.fit.size.height + 2 * SourcePictures.Fit.padding
                )
                hint = frame
                NSColor.separatorColor.setStroke()
                let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
                outline.lineWidth = 1
                outline.stroke()
                picture.origin = NSPoint(x: frame.midX - picture.width / 2, y: frame.minY + SourcePictures.Fit.padding)
            } else {
                picture.origin = NSPoint(x: left, y: top)
                hint = picture
            }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: picture, xRadius: 6, yRadius: 6).addClip()
            swap.image.draw(
                in: picture,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
            NSGraphicsContext.restoreGraphicsState()
            if !swap.diagram, !swap.caption.isEmpty {
                NSAttributedString(
                    string: swap.caption,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11 * AppConfig.textZoom),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]
                )
                .draw(at: NSPoint(x: left, y: picture.maxY + 4))
            }
            if index == hoveredSwap { drawHint(swap.label, in: hint) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawSwapped(in: dirtyRect)
        drawTableBars(in: dirtyRect)
        for suggestion in suggestions {
            guard let laid = laid(suggestion), laid.lines.contains(where: { $0.intersects(dirtyRect) }) else {
                continue
            }
            // Over the text that follows on the line, which it hides: no tint, as a tint in the accent is the
            // selection.
            AppConfig.color(\.background).setFill()
            for line in laid.lines { line.fill() }
            laid.layoutManager.drawGlyphs(
                forGlyphRange: NSRange(location: 0, length: laid.layoutManager.numberOfGlyphs),
                at: laid.origin
            )
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // The band follows the caret, and a table scrolls to it.
        needsDisplay = true
        if !stillSelecting { revealCaretInTable() }
    }
}
