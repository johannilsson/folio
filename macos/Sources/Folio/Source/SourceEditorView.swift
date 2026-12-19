import AppKit
import FolioKit

/// The markdown source, edited in place: line numbers and a text view that is as tall as its text,
/// inside the window's scroll view. It saves a moment after typing stops, follows the file when
/// something else changes it, draws the annotations as highlights, and is the annotation UI's surface
/// while the source is showing (`AnnotationSurface`).
@MainActor
final class SourceEditorView: NSView, AnnotationSurface, NSTextViewDelegate, NSTextStorageDelegate {
    static let gutterWidth: CGFloat = 44
    private static let insets = NSSize(width: 8, height: 16)
    private static let saveDelay: TimeInterval = 0.3

    let textView = SourceTextView()
    private let lineNumbers = LineNumberView()
    private(set) var document: Document?

    /// The text is a different height now (typing, a reload); whoever scrolls it has to know.
    var onHeightChange: ((CGFloat) -> Void)?
    var onAnchors: (([AnchorRect]) -> Void)?
    var onSelection: ((SelectionInfo?) -> Void)?
    var onFocus: ((String?) -> Void)?
    var onHover: ((String?) -> Void)?
    var emphasized: Set<String> = [] {
        didSet {
            guard emphasized != oldValue else { return }
            marks.emphasize(emphasized)
            applyMarks(changedOnly: true)
        }
    }
    var motionClock: FrameClock? {
        get { marks.clock }
        set { marks.clock = newValue }
    }
    var onPointer: (() -> Void)?

    private var saveTimer: Timer?
    /// Typed since the file was last written.
    private(set) var hasUnsavedEdits = false
    /// The file as it was last read or written here: a save finds out from it whether someone
    /// else changed the file meanwhile.
    private var base = ""
    private var replacingText = false

    private var pending: [Annotation] = []
    /// Where each pending annotation is in the text, as UTF-16 ranges, kept right through edits.
    private(set) var ranges: [String: NSRange] = [:]
    private var pendingRange: (from: Int, to: Int)?
    private var flash: String?
    private var lastLayoutWidth: CGFloat = 0
    /// The file as last committed: the change marks compare the text with it.
    private let committed = CommittedCopy()
    /// How the text differs from `committed`, worked out again as it is typed.
    private(set) var changes = LineChanges.none
    /// Room after lines for the cards under them, when the cards are inline.
    private let room = InlineRoom()
    private let tables = TableScroller()
    /// New marks lighting up and gone ones fading out.
    private let marks = MarkMotion()
    /// What the marks drew last, so that their motion draws again only what changed.
    private let painter = MarkPainter()

    override init(frame: NSRect) {
        super.init(frame: frame)
        committed.onChange = { [weak self] in self?.updateChanges() }
        textView.delegate = self
        textView.textStorage?.delegate = self
        textView.textContainerInset = Self.insets
        textView.layoutManager?.delegate = room
        textView.room = room
        textView.tables = tables
        marks.redraw = { [weak self] in self?.applyMarks(changedOnly: true) }
        lineNumbers.textView = textView
        lineNumbers.onToggleChange = { [weak self] id in self?.toggleChange(id) }
        textView.onToggleChange = { [weak self] id in self?.toggleChange(id) }
        textView.onPointer = { [weak self] in self?.onPointer?() }
        textView.onClick = { [weak self] index in self?.clicked(at: index) }
        textView.onHover = { [weak self] index in self?.onHover?(self?.annotation(hovering: index)) }
        addSubview(lineNumbers)
        addSubview(textView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: the document

    /// Shows `document`: a different file has its own text, history and annotations.
    func load(_ document: Document) {
        flushSave()
        self.document = document
        ranges = [:]
        pending = []
        pendingRange = nil
        marks.reset()
        replace(with: (try? document.readFile()) ?? "", keepingSelection: false)
        refreshCommitted()
        // Undo never reaches into the previous file.
        textView.history.removeAllActions()
        annotationsChanged([])
    }

    /// The file changed under us (an agent, `folio accept`): take the new text, unless typing is
    /// still waiting to be saved; the save then asks which to keep. Returns whether the text changed.
    @discardableResult
    func reloadFromDisk() -> Bool {
        guard !hasUnsavedEdits, let document, let text = try? document.readFile(), text != textView.string else { return false }
        replace(with: text, keepingSelection: true)
        // The history holds ranges of text that is gone.
        textView.history.removeAllActions()
        reanchor()
        runFlash()
        return true
    }

    /// Replaces the whole text without it counting as the reader's typing: no undo step, no save.
    private func replace(with text: String, keepingSelection: Bool) {
        let selection = textView.selectedRange()
        replacingText = true
        // A reload keeps the room for the cards: dropping it would move the text being read up by the
        // cards above it until they are laid out again. A different file starts without.
        if !keepingSelection {
            room.reset()
            tables.reset()
        }
        textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: (textView.string as NSString).length), with: text)
        textStyled()
        let length = (text as NSString).length
        textView.setSelectedRange(keepingSelection ? NSRange(location: min(selection.location, length), length: 0) : NSRange(location: 0, length: 0))
        replacingText = false
        hasUnsavedEdits = false
        base = text
        relayout()
    }

    /// Writes typed text to the file now. Returns whether it is saved: when the write fails, or
    /// someone else changed the file since it was read, the reader is told and the text stays
    /// unsaved, so an outside change does not replace it.
    @discardableResult
    func flushSave() -> Bool {
        saveTimer?.invalidate()
        saveTimer = nil
        guard hasUnsavedEdits, let document else { return true }
        if let onDisk = try? document.readFile(), onDisk != base, onDisk != textView.string {
            askAboutOutsideChange(onDisk)
            return false
        }
        do {
            try document.writeFile(textView.string)
            base = textView.string
            hasUnsavedEdits = false
            return true
        } catch {
            if let window, window.attachedSheet == nil {
                NSAlert(error: error).beginSheetModal(for: window)
            } else if window == nil {
                NSApp.presentError(error)
            }
            return false
        }
    }

    /// The file changed while typing waited to be saved: the reader keeps one of the two.
    private func askAboutOutsideChange(_ onDisk: String) {
        guard let document, window?.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "The file was changed by another program"
        alert.informativeText = "“\(document.file.lastPathComponent)” changed on disk while you were typing. Keep your version, or use the file as it is now?"
        alert.addButton(withTitle: "Keep Mine")
        alert.addButton(withTitle: "Use the File")
        let answer: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, self.document === document else { return }
            if response == .alertFirstButtonReturn {
                base = onDisk
                flushSave()
            } else {
                hasUnsavedEdits = false
                if !reloadFromDisk() { base = textView.string }
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: answer) } else { answer(alert.runModal()) }
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.flushSave() }
        }
    }

    // MARK: text changes

    func textDidChange(_ notification: Notification) {
        guard !replacingText else { return }
        hasUnsavedEdits = true
        scheduleSave()
        textStyled()
        relayout()
        // Typing keeps the caret in view, wherever the edit came from.
        textView.scrollRangeToVisible(textView.selectedRange())
        reportAnchors()
        reportSelection()
    }

    /// Highlights, numbers the lines, and draws the annotations again: all that depends on the characters.
    private func textStyled() {
        guard let storage = textView.textStorage else { return }
        tables.setTables(MarkdownHighlighter.tables(in: storage.string))
        MarkdownHighlighter.apply(to: storage, zoom: AppConfig.textZoom)
        var starts = [0]
        let text = storage.string as NSString
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            if enclosing.upperBound < text.length { starts.append(enclosing.upperBound) }
        }
        // A final newline starts one more (empty) line.
        if text.length > 0, text.character(at: text.length - 1) == 0x0A, starts.last != text.length { starts.append(text.length) }
        lineNumbers.lineStarts = starts
        updateChanges()
        applyMarks()
    }

    // MARK: change marks

    /// Reads the file as committed again if HEAD has moved since it was read (a commit, a checkout): on
    /// loading the file, on a change on disk, and when the window comes forward.
    func refreshCommitted() {
        guard let document else { return }
        committed.refresh(document.file)
    }

    /// Compares the text with the committed one, for the marks and Go ▸ Next Change.
    private func updateChanges() {
        changes = committed.text.map { LineChanges(committed: $0, now: textView.string) } ?? .none
        lineNumbers.changes = changes
        showOpenChanges()
        onChangesChanged?()
    }

    /// The runs of changes (`LineChanges.changes`, by index) opened in place: HEAD's lines are drawn between the file's.
    private(set) var openChanges: Set<Int> = []

    /// A change's bar in the gutter was tapped: it opens, or closes.
    func toggleChange(_ id: Int) {
        if openChanges.contains(id) { openChanges.remove(id) } else { openChanges.insert(id) }
        showOpenChanges()
    }

    /// The space left after a character for HEAD's words that were taken out just after it, by the character's offset:
    /// what the text view was given last.
    private var gaps: [Int: CGFloat] = [:]

    /// Shows what HEAD had where each open change is (`SourceDiff`): words taken out inside a line are drawn struck
    /// through just where they were, in space left after the character before them; whole lines taken out are drawn
    /// above the line that follows them, in room left after the line before. The words that are new are the file's
    /// own text, underlined, and edited as any other. The gutter marks them.
    private func showOpenChanges() {
        let open = openChanges.filter { $0 < changes.changes.count }
        lineNumbers.openChanges = open
        var blocks: [SourceTextView.RemovedBlock] = []
        var words: [SourceTextView.RemovedWords] = []
        var added: [NSRange] = []
        if let committedText = committed.text {
            let old = LineChanges.lines(committedText)
            let starts = lineNumbers.lineStarts
            let text = textView.string as NSString
            func offset(ofLine line: Int) -> Int { line < starts.count ? starts[line] : text.length }
            for id in open.sorted() {
                let change = changes.changes[id]
                let start = offset(ofLine: change.lines.lowerBound), end = offset(ofLine: change.lines.upperBound)
                let was = change.committed.isEmpty ? "" : old[change.committed].joined(separator: "\n") + "\n"
                let diff = SourceDiff(committed: was, now: end > start ? text.substring(with: NSRange(location: start, length: end - start)) : "",
                                      at: start, in: textView.string)
                added += diff.added
                words += diff.inline.map { .init(at: $0.at, text: $0.text) }
                for lines in diff.whole {
                    // Above the first line there is no line to leave room after: not shown yet.
                    let before = offset(ofLine: lines.line)
                    if before > 0 { blocks.append(.init(id: id, kind: change.kind, after: before - 1, lines: lines.lines)) }
                }
            }
        }
        textView.removedBlocks = blocks
        textView.removedWords = words
        textView.addedWords = added
        fitGaps(for: words)
        fitSuggestions()
        lineNumbers.needsDisplay = true
    }

    /// Leaves the space for the words in `words` after the character before each: an extra advance (`kern`) on it,
    /// which is a look of the text, not text. The text is styled again at every edit, which takes it away: this runs
    /// after that.
    private func fitGaps(for words: [SourceTextView.RemovedWords]) {
        guard let storage = textView.textStorage else { return }
        var new: [Int: CGFloat] = [:]
        for word in words where word.at > 0 && word.at <= storage.length { new[word.at - 1, default: 0] += textView.ghostWidth(word.text) }
        guard !new.isEmpty || !gaps.isEmpty else { return }
        storage.beginEditing()
        storage.removeAttribute(.kern, range: NSRange(location: 0, length: storage.length))
        for (index, width) in new { storage.addAttribute(.kern, value: width, range: NSRange(location: index, length: 1)) }
        storage.endEditing()
        let moved = new != gaps
        gaps = new
        if moved { relayout() }
    }

    /// The runs of changes were worked out again: the toolbar counts them.
    var onChangesChanged: (() -> Void)?

    /// Go ▸ Next Change and Previous Change: the caret goes to the start of the next (or previous) run of
    /// changed lines, round from the last to the first, and the window shows it. Returns whether there is one.
    @discardableResult
    func goToChange(forward: Bool) -> Bool {
        let caret = lineNumbers.line(at: textView.selectedRange().location)
        guard let change = forward ? changes.next(after: caret) : changes.previous(before: caret) else { return false }
        let line = changes.line(of: change)
        let starts = lineNumbers.lineStarts
        let location = line < starts.count ? starts[line] : (textView.string as NSString).length
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        return true
    }

    /// Edits move the annotations with the text they are about, as a text editor does.
    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            guard !replacingText else { return }
            let oldEnd = editedRange.upperBound - delta
            func map(_ position: Int) -> Int {
                if position <= editedRange.location { return position }
                if position >= oldEnd { return position + delta }
                return editedRange.location + editedRange.length
            }
            ranges = ranges.mapValues { NSRange(location: map($0.location), length: max(0, map($0.upperBound) - map($0.location))) }
            room.shift(map)
            tables.shift(map)
            if let pendingRange { self.pendingRange = (map(pendingRange.from), map(pendingRange.to)) }
        }
    }

    /// The text's zoom changed (View ▸ Bigger Text…): the text is styled again at the new size, and the cards follow it.
    func zoomChanged() {
        textView.typingAttributes = MarkdownHighlighter.typingAttributes(zoom: AppConfig.textZoom)
        textStyled()
        relayout()
        reportAnchors()
    }

    // MARK: layout

    /// Lays the text out at `width` and returns how tall it is (at least `minHeight`).
    @discardableResult
    func layoutContent(width: CGFloat, minHeight: CGFloat) -> CGFloat {
        lastLayoutWidth = width
        let textWidth = max(100, width - Self.gutterWidth)
        textView.frame = NSRect(x: Self.gutterWidth, y: 0, width: textWidth, height: max(textView.frame.height, 1))
        // The width moves where a suggestion's text wraps.
        _ = room.setDrawn(textView.drawnRoom(), in: textView)
        let height = contentHeight(minHeight: minHeight)
        textView.frame.size.height = height
        lineNumbers.frame = NSRect(x: 0, y: 0, width: Self.gutterWidth, height: height)
        frame = NSRect(x: 0, y: 0, width: width, height: height)
        return height
    }

    private func contentHeight(minHeight: CGFloat) -> CGFloat {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return minHeight }
        layoutManager.ensureLayout(for: container)
        let used = max(layoutManager.usedRect(for: container).maxY, layoutManager.extraLineFragmentRect.maxY)
        // Room under the last line to scroll past, as the web editor had.
        return max(minHeight, ceil(used + 2 * Self.insets.height + 16))
    }

    /// The text changed its height: the frame follows, and so does the scroll view.
    private func relayout() {
        guard lastLayoutWidth > 0 else { return }
        let before = frame.height
        let height = contentHeight(minHeight: 0)
        guard abs(height - before) > 0.5 else { return }
        textView.frame.size.height = height
        lineNumbers.frame.size.height = height
        frame.size.height = height
        onHeightChange?(height)
    }

    // MARK: annotations on the text

    func animateMarks(arriving: Set<String>, leaving: Set<String>) {
        marks.begin(arriving: arriving, leaving: pending.filter { leaving.contains($0.id) }.compactMap { annotation in
            ranges[annotation.id].map { (annotation, $0) }
        })
    }

    func annotationsChanged(_ pending: [Annotation]) {
        self.pending = pending
        reanchor()
    }

    /// Anchors the pending annotations in the text as it is now, with the same matcher the CLI uses.
    func reanchor() {
        ranges = TextSurface.anchor(pending, in: textView.string)
        applyMarks()
        reportAnchors()
    }

    /// Draws each annotation over its text without touching the text; with `changedOnly` (the marks moving),
    /// only where they changed.
    private func applyMarks(changedOnly: Bool = false) {
        let pendingText = pendingRange.map { NSRange(location: $0.from, length: $0.to - $0.from) }
        let drawn = marks.marks(pending: pending, ranges: ranges)
        textView.insertPoints = TextSurface.applyMarks(in: textView, painter: painter, changedOnly: changedOnly, pending: drawn.pending,
                                                       ranges: drawn.ranges, pendingRange: pendingText,
                                                       emphasis: drawn.emphasis, strength: drawn.strength)
        // The text a replace or insert would put in, shown after the struck text / at the marker.
        textView.suggestions = pending.compactMap { annotation in
            guard let range = ranges[annotation.id], let text = annotation.replacement, !text.isEmpty else { return nil }
            switch annotation.kind {
            case .replace: return (range.upperBound, text, emphasized.contains(annotation.id))
            case .insert: return (range.location, text, emphasized.contains(annotation.id))
            default: return nil
            }
        }
        fitSuggestions()
    }

    /// Leaves room under the lines a suggestion's text wraps past, and the frame follows.
    private func fitSuggestions() {
        if room.setDrawn(textView.drawnRoom(), in: textView) { relayout() }
    }

    private func reportAnchors() {
        guard !replacingText else { return }
        let anchors: [AnchorRect] = pending.compactMap { annotation in
            guard let range = ranges[annotation.id], let spot = TextSurface.position(of: range.location, in: textView) else { return nil }
            return AnchorRect(id: annotation.id, from: range.location, top: spot.top, bottom: spot.bottom, left: spot.left,
                              row: row(at: max(range.location, range.upperBound - 1)))
        }
        onAnchors?(anchors)
    }

    private func reportSelection() {
        guard !replacingText else { return }
        let range = textView.selectedRange()
        onSelection?(TextSurface.selection(in: textView, displayRange: range, fileRange: range, document: textView.string))
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        reportSelection()
    }

    private func annotation(hovering index: Int?) -> String? {
        index.flatMap { TextSurface.annotation(at: $0, in: pending, ranges: ranges, strict: true) }
    }

    func annotationUnderMouse() -> String? {
        guard let window else { return nil }
        return annotation(hovering: TextSurface.character(at: textView.convert(window.mouseLocationOutsideOfEventStream, from: nil), in: textView))
    }

    /// A click on a character: the annotation there takes the focus, or none.
    private func clicked(at index: Int?) {
        guard let index else { onFocus?(nil); return }
        onFocus?(TextSurface.annotation(at: index, in: pending, ranges: ranges))
    }

    // MARK: AnnotationSurface

    var hasKeyboardFocus: Bool { window?.firstResponder === textView }

    func focusText() {
        window?.makeFirstResponder(textView)
    }

    func collapseSelection() {
        textView.setSelectedRange(NSRange(location: textView.selectedRange().upperBound, length: 0))
    }

    func setPending(_ range: (from: Int, to: Int)?) {
        pendingRange = range
        applyMarks()
    }

    func select(annotation id: String) {
        guard let range = ranges[id] else { return }
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
    }

    func select(passage text: String, before: String) -> (top: Double, bottom: Double)? {
        guard let range = TextSurface.anchorPassage(text: text, before: before, in: textView.string),
              let spot = TextSurface.position(of: range.location, in: textView) else { return nil }
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        return (spot.top, spot.bottom)
    }

    func flush() async {
        flushSave()
    }

    /// Puts the caret at `offset` in the text, and says where that is.
    func select(offset: Int) -> (top: Double, bottom: Double)? {
        let offset = min(offset, (textView.string as NSString).length)
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: offset, length: 0))
        guard let spot = TextSurface.position(of: offset, in: textView) else { return nil }
        return (spot.top, spot.bottom)
    }

    func flashAfterReload(_ text: String) {
        flash = text
    }

    /// Briefly highlights the text an accepted suggestion put in.
    private func runFlash() {
        guard let text = flash else { return }
        flash = nil
        TextSurface.flash(text, in: textView, painter: painter) { [weak self] in self?.applyMarks() }
    }

    // MARK: inline cards

    /// The line of the file that holds the character at `index`: a card goes after its last wrapped line.
    func row(at index: Int) -> CardLayout.Row? {
        let text = textView.string as NSString
        guard text.length > 0 else { return nil }
        let line = text.paragraphRange(for: NSRange(location: min(max(0, index), text.length - 1), length: 0))
        return TextSurface.row(ending: line.upperBound - 1, in: textView, room: room)
    }

    /// The source shows the file itself: a character on screen is the file's.
    func row(again row: CardLayout.Row) -> CardLayout.Row? {
        self.row(at: row.end)
    }

    func setInlineRoom(_ new: [Int: CGFloat]) -> Bool {
        guard room.set(new, in: textView) else { return false }
        relayout()
        textView.needsDisplay = true
        lineNumbers.needsDisplay = true
        reportAnchors()
        return true
    }

    func lineMark(at y: CGFloat) -> (index: Int, top: CGFloat)? {
        TextSurface.mark(at: y, in: textView)
    }

    func lineTop(of index: Int) -> CGFloat? {
        TextSurface.position(of: index, in: textView).map { CGFloat($0.top) }
    }

    /// As wide as the text, up to the preview's text column: a card the width of a wide window is hard to read.
    var inlineColumn: (left: CGFloat, width: CGFloat) {
        (textView.frame.minX + Self.insets.width, max(100, min(PreviewView.column, textView.frame.width - 2 * Self.insets.width)))
    }

    /// Where each line starts, for the self-test.
    var lineStartsForTest: [Int] { lineNumbers.lineStarts }

    // MARK: undo

    var canUndo: Bool { textView.history.canUndo }
    var canRedo: Bool { textView.history.canRedo }

    func undo() { textView.history.undo() }
    func redo() { textView.history.redo() }

    // MARK: finding

    /// Selects the next (or previous) match of `text`, wrapping round. Returns whether there is one.
    @discardableResult
    func find(_ text: String, backwards: Bool) -> Bool {
        TextSurface.find(text, backwards: backwards, in: textView)
    }
}
