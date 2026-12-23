import AppKit
import FolioKit

/// The rendered markdown, drawn natively: a read-only text view built from the file's markdown
/// (`PreviewBuilder`), with the annotations drawn over it and the annotation UI's surface while the
/// preview is showing (`AnnotationSurface`). Anchoring and the words a comment is anchored by come
/// from Rust against the markdown itself; `PreviewText` maps between that and what is on screen.
@MainActor
final class PreviewView: NSView, AnnotationSurface {
    private static let insets = NSSize(width: 32, height: 24)
    /// The text column. A window wider than it leaves the rest at the sides, which only tables and
    /// pictures use.
    static let column: CGFloat = 760
    /// The column at the text's zoom (`AppConfig.textZoom`): bigger text keeps as many words on a line.
    private var column: CGFloat { Self.column * AppConfig.textZoom }

    let textView = PreviewTextView()
    private(set) var document: Document?

    /// The text is a different height now (a reload, a suggestion's preview); whoever scrolls it has to know.
    var onHeightChange: ((CGFloat) -> Void)?
    var onAnchors: (([AnchorRect]) -> Void)?
    /// The runs of changes that are open, where they are: each gets a card.
    var onChanges: (([ChangeAnchor]) -> Void)?
    var onSelection: ((SelectionInfo?) -> Void)?
    var onFocus: ((String?) -> Void)?
    /// How a link into Folio (to an annotation, a passage, a wiki page) stands, asked when the text is built
    /// and again on a click: the window knows what is open.
    var linkState: (URL) -> PreviewBuilder.LinkState = { _ in .live }
    /// A click on a live link into Folio.
    var onLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// A click on a link to another file, written relative to this one.
    var onFileLink: (URL) -> Void = { _ in }
    /// What `linkState` said of each link in the text, to see when one has changed.
    private var linkSignature: [String] = []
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

    private var markdown = ""
    private var base = PreviewText()
    private var model = PreviewText()
    /// The suggestions whose preview is in the text now: a rebuild only touches the text when these change.
    private var ghosts: [String] = []
    private var pending: [Annotation] = []
    /// Where each pending annotation is in the file (UTF-16), and in the text on screen.
    private var sourceRanges: [String: NSRange] = [:]
    private(set) var ranges: [String: NSRange] = [:]
    private var ghostRanges: [String: NSRange] = [:]
    private var pendingRange: (from: Int, to: Int)?
    private var flash: String?
    private var lastLayoutWidth: CGFloat = 0
    private var lastReportedWidth: CGFloat = 0
    /// How wide the text container is, and how far the text column is in from its sides.
    private var containerWidth: CGFloat = 0
    private var side: CGFloat = 0
    /// The `side` the paragraph styles of the text have now.
    private var appliedSide: CGFloat = 0
    private var rebuilding = false
    /// The pictures (images, diagrams) asked for and had, by `PreviewAsset.key`.
    private var requested: Set<String> = []
    private var pictures: [String: NSImage] = [:]
    /// Stand-ins for diagrams that did not draw.
    private var stand: [String: NSImage] = [:]
    /// What the page said of each block of code (`PreviewCode.key`), and which it has been asked about.
    private var tokens: [String: [(range: NSRange, scope: String)]] = [:]
    private var highlightRequested: Set<String> = []
    /// Room after rows for the cards under them, when the cards are inline.
    private let room = InlineRoom()
    /// New marks lighting up and gone ones fading out.
    private let marks = MarkMotion()
    /// What the marks drew last, so that their motion draws again only what changed.
    private let painter = MarkPainter()
    /// The file as last committed: the bars beside the text compare the file with it.
    private let committed = CommittedCopy()
    /// Where the lines changed since the last commit are shown, for the bars and Go ▸ Next Change.
    private(set) var changes = PreviewChanges.empty
    /// The runs of changes (`PreviewChanges.Run.id`) opened in place: the words taken out put back, struck
    /// through, and the new words underlined.
    var openChanges: Set<Int> = [] {
        didSet {
            guard openChanges != oldValue else { return }
            onOpenChanges?(openChanges)
            rebuild()
        }
    }

    /// The open runs changed: `AnnotationController` gives them to the source too, so what is open follows the reader
    /// from one view to the other.
    var onOpenChanges: ((Set<Int>) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        committed.onChange = { [weak self] in self?.rebuild() }
        textView.onToggleChange = { [weak self] id in self?.toggleChange(id) }
        textView.delegate = self
        textView.layoutManager?.delegate = room
        marks.redraw = { [weak self] in self?.applyMarks(changedOnly: true) }
        textView.onPointer = { [weak self] in self?.onPointer?() }
        textView.onClick = { [weak self] index in self?.clicked(at: index) }
        textView.onHover = { [weak self] index in self?.hovered(at: index) }
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: the document

    /// Shows `document`: a different file has its own text and annotations.
    func load(_ document: Document) {
        self.document = document
        markdown = ""
        pending = []
        pendingRange = nil
        marks.reset()
        room.reset()
        setMarkdown((try? document.readFile()) ?? "")
        annotationsChanged([])
        refreshCommitted()
    }

    // MARK: change marks

    /// Reads the file as committed again if HEAD has moved since it was read: on loading the file, on a
    /// change on disk, and when the window comes forward.
    func refreshCommitted() {
        guard let document else { return }
        committed.refresh(document.file)
    }

    /// Where the file differs from the committed one in the text shown, for the bars and Go ▸ Next Change.
    private func updateChanges() {
        changes = makeChanges(in: model)
        // An open run's bar covers the words put back into it as well.
        let covered = PreviewChanges(
            runs: changes.runs.map { run in
                guard openChanges.contains(run.id) else { return run }
                let prefix = "change:\(run.id):"
                return run.shown(
                    at: ghostRanges.filter { $0.key.hasPrefix(prefix) }.values.reduce(run.range) {
                        NSUnionRange($0, $1)
                    }
                )
            }
        )
        changes = covered
        textView.openChanges = openChanges
        textView.changes = covered
        textView.window?.invalidateCursorRects(for: textView)
        onRunsChanged?()
    }

    /// The runs of changes were worked out again: the toolbar counts them.
    var onRunsChanged: (() -> Void)?

    /// Where the file differs from the committed one, as `preview` shows it.
    private func makeChanges(in preview: PreviewText) -> PreviewChanges {
        guard let text = committed.text else { return .empty }
        return PreviewChanges(
            LineChanges(committed: text, now: markdown, merging: false),
            committed: text,
            markdown: markdown,
            preview: preview,
            accepted: found.acceptedRanges,
            reviewed: found.reviewedRanges
        )
    }

    /// A change bar was tapped: its run opens in place, or closes.
    private func toggleChange(_ id: Int) {
        if openChanges.contains(id) { openChanges.remove(id) } else { openChanges.insert(id) }
        rebuild()
    }

    /// Text put into the preview that is not in the file: what a suggestion would put in, the words a change took out.
    private struct Ghost {
        let location: Int
        /// The annotation's id, or `change:<run>:<number>`.
        let id: String
        let text: NSAttributedString
    }

    /// What opening the runs in place changes in the text: the added words in green (the file's ranges of `base`),
    /// and the words taken out put back, faded and struck in red, as ghosts that are not in the file. The run's band
    /// is drawn by the text view.
    private func openRuns() -> (
        marks: [(range: NSRange, attributes: [NSAttributedString.Key: Any])],
        ghosts: [Ghost]
    ) {
        var marks: [(range: NSRange, attributes: [NSAttributedString.Key: Any])] = []
        var ghosts: [Ghost] = []
        let all = makeChanges(in: base).runs.filter { openChanges.contains($0.id) }
        let text = markdown as NSString
        for run in all {
            let diff = run.wordDiff(in: markdown)
            for added in WordDiff.words(in: diff.added, of: markdown) {
                guard let shown = base.displayRange(forSource: added) else { continue }
                // Green, with a hairline at half strength under it, as the source has.
                marks.append(
                    (
                        shown,
                        [
                            .foregroundColor: AnnotationStyle.added, .folioAdded: run.id,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                            .underlineColor: AnnotationStyle.added.withAlphaComponent(0.5),
                        ]
                    )
                )
            }
            for (number, removed) in diff.removed.enumerated() {
                var shownText = WordDiff.shown(removed.text)
                // A word that a new one takes the place of is set off from it by a thin space.
                if let last = shownText.last, !last.isWhitespace,
                    diff.added.contains(where: { $0.location == removed.at })
                {
                    shownText += "\u{2009}"
                }
                // Words taken out at the start of a line, or of a table's cell, go before the text that is there now; a
                // position that snapped back to the end of the cell before it would put them in the wrong column.
                let atLineStart =
                    removed.at == 0 || text.character(at: removed.at - 1) == NSString.lineBreak
                    || base.startsShownText(atSource: removed.at)
                guard !shownText.isEmpty, let at = base.displayLocation(forSource: removed.at, end: !atLineStart) else {
                    continue
                }
                let id = "change:\(run.id):\(number)"
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: PreviewBuilder.bodySize * AppConfig.textZoom),
                    .foregroundColor: NSColor.labelColor.withAlphaComponent(0.5),
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: AnnotationStyle.removed.withAlphaComponent(0.75),
                    .folioGhost: id,
                ]
                if let style = ghostStyle(at: at) { attributes[.paragraphStyle] = style }
                ghosts.append(
                    Ghost(location: at, id: id, text: NSAttributedString(string: shownText, attributes: attributes))
                )
            }
        }
        return (marks, ghosts)
    }

    /// Go ▸ Next Change and Previous Change: the caret goes to the next (or previous) run of text changed since
    /// the last commit, round from the last to the first, and says where that is.
    /// The run it goes to opens in place and the one it leaves closes: from the run that is open, or from the caret.
    func goToChange(forward: Bool) -> (top: Double, bottom: Double)? {
        let caret = textView.selectedRange().location
        guard
            let run = changes.step(
                from: forward ? openChanges.max() : openChanges.min(),
                caret: caret,
                forward: forward
            )
        else {
            return nil
        }
        return open(run)
    }

    /// Go ▸ Toggle Change: the run the caret is in (or the next one after it) opens, or closes; the others stay as they
    /// are.
    func toggleChangeAtCaret() {
        if let run = runAtCaret() { toggleChange(run.id) }
    }

    /// The run the caret is in, or the next one after it.
    func runAtCaret() -> PreviewChanges.Run? {
        let caret = textView.selectedRange().location
        return changes.runs.first(where: { NSLocationInRange(caret, $0.range) || caret == $0.range.upperBound })
            ?? changes.step(from: nil, caret: caret, forward: true)
    }

    /// Opens `run` and closes the others; returns where it is.
    private func open(_ run: PreviewChanges.Run) -> (top: Double, bottom: Double)? {
        openChanges = [run.id]
        rebuild()
        // Opening puts the removed words in the text: the run is where it is now.
        let shown = changes.runs.first { $0.id == run.id } ?? run
        guard let spot = TextSurface.position(of: shown.range.location, in: textView) else { return nil }
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: shown.range.location, length: 0))
        return (spot.top, spot.bottom)
    }

    /// After a change was kept: the next run nothing explains opens, from the one kept (at the displayed `location`)
    /// on, and the one kept closes. With none left they all close.
    func openNextUnreviewed(after location: Int) -> (top: Double, bottom: Double)? {
        guard changes.unreviewed > 0, let run = changes.step(from: nil, caret: location, forward: true) else {
            openChanges = []
            rebuild()
            return nil
        }
        return open(run)
    }

    /// Where the run `id` is shown (its first character), or nil when it is not there.
    func shownLocation(ofChange id: Int) -> Int? {
        changes.runs.first { $0.id == id }?.range.location
    }

    /// Puts the lines of the run back as committed, and opens what takes its place.
    func revertChange(_ id: Int) {
        guard let document, let run = changes.runs.first(where: { $0.id == id }) else { return }
        do { try document.writeFile(run.reverting(markdown)) } catch { return }
        openChanges = [id]
        reloadFromDisk()
    }

    /// Selects the text of the run, for a comment on it. Returns whether it has any.
    @discardableResult
    func selectChange(_ id: Int) -> Bool {
        guard let run = changes.runs.first(where: { $0.id == id }), run.kind != .deleted, run.range.length > 0 else {
            return false
        }
        textView.setSelectedRange(run.range)
        return true
    }

    /// Tells where the open runs are, for their cards.
    private func reportChanges() {
        let total = changes.runs.count
        let open: [ChangeAnchor] = changes.runs.enumerated().compactMap { index, run in
            guard openChanges.contains(run.id), let first = TextSurface.position(of: run.range.location, in: textView),
                let last = TextSurface.position(of: max(run.range.location, run.range.upperBound - 1), in: textView)
            else { return nil }
            return ChangeAnchor(
                id: run.id,
                kind: run.kind,
                top: first.top,
                bottom: last.bottom,
                left: first.left,
                from: run.source.location,
                line: run.line,
                number: index + 1,
                total: total,
                summary: run.summary,
                state: found.state(of: run, in: markdown)
            )
        }
        onChanges?(open)
    }

    /// The file changed (an agent, an accept, the source editor): take the new text. Returns whether it changed.
    @discardableResult
    func reloadFromDisk() -> Bool {
        guard let document, let text = try? document.readFile(), text != markdown else { return false }
        setMarkdown(text)
        rebuild()
        runFlash()
        return true
    }

    /// How PlantUML is drawn changed (Settings ▸ Diagrams): a block may now be a diagram or code, and one
    /// drawn before is drawn again the new way.
    func plantUMLChanged() {
        guard document != nil else { return }
        requested = requested.filter { !$0.hasPrefix("plantuml:") }
        pictures = pictures.filter { !$0.key.hasPrefix("plantuml:") }
        stand = stand.filter { !$0.key.hasPrefix("plantuml:") }
        setMarkdown(markdown)
        rebuild()
    }

    /// What the sidecar says about the changes since the last commit: the suggestions accepted in this file, whose text
    /// explains the runs it is all of, and the marks the reader made on changes (Keep). Set by `AnnotationController`
    /// from the store.
    var explanations: (accepted: [Annotation], reviewed: [Annotation]) = ([], []) {
        didSet {
            guard explanations.accepted != oldValue.accepted || explanations.reviewed != oldValue.reviewed else {
                return
            }
            anchorExplanations()
            rebuild()
        }
    }
    /// Where the accepted suggestions put their text in the file now, and the marks are (`ChangeExplanations`).
    private var found = ChangeExplanations()

    private func anchorExplanations() {
        found = ChangeExplanations(accepted: explanations.accepted, reviewed: explanations.reviewed, in: markdown)
    }

    /// What to write down to mark the run `id` as reviewed (`PreviewChanges.reviewMark`).
    func reviewMark(for id: Int) -> TextPlace? {
        changes.run(id: id).flatMap { PreviewChanges.reviewMark(of: $0, in: markdown) }
    }

    private func setMarkdown(_ text: String) {
        markdown = text
        anchorExplanations()
        base = PreviewBuilder.build(
            text,
            base: document?.file.deletingLastPathComponent(),
            plantUML: AppConfig.renderPlantUML,
            zoom: AppConfig.textZoom,
            linkState: linkState
        )
        linkSignature = currentLinkSignature()
        ghosts = []
        ghostRanges = [:]
        model = base
        rebuilding = true
        // The room for inline cards stays (see `reloadFromDisk`): the controller lays it out again.
        textView.textStorage?.setAttributedString(base.text)
        rebuilding = false
        appliedSide = 0
        applyColumn()
        pruneCaches()
        loadPictures()
        loadHighlights()
        applyHighlights()
        fitPictures()
        // The new text is as tall as it is, whatever the last one was.
        relayout()
    }

    // MARK: layout

    /// Lays the text out at `width` and returns how tall it is (at least `minHeight`).
    @discardableResult
    func layoutContent(width: CGFloat, minHeight: CGFloat) -> CGFloat {
        let width = max(width, 200)
        lastLayoutWidth = width
        let inset = Self.insets
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        containerWidth = max(100, width - 2 * inset.width)
        side = max(0, (containerWidth - column) / 2)
        textView.columnInset = side
        textView.frame = NSRect(x: 0, y: 0, width: width, height: max(textView.frame.height, 1))
        applyColumn()
        fitPictures()
        let before = frame.height
        let height = contentHeight(minHeight: minHeight)
        textView.frame.size.height = height
        frame = NSRect(x: 0, y: 0, width: width, height: height)
        // Text that moved (a narrower column, a picture that now has its size) moves the cards with it.
        if abs(height - before) > 0.5 || width != lastReportedWidth {
            lastReportedWidth = width
            reportAnchors()
        }
        // The report may have changed the room for inline cards, and with it the height.
        return max(frame.height, minHeight)
    }

    // MARK: the text column

    /// Puts the text in its column: each paragraph is indented by `side` and stops short of the right
    /// side by as much, except the ones that may be wider (pictures) and the tables, whose width and
    /// left margin are set here too.
    private func applyColumn() {
        guard let storage = textView.textStorage else { return }
        let delta = side - appliedSide
        if abs(delta) > 0.01, storage.length > 0 {
            appliedSide = side
            let text = storage.string as NSString
            var changes: [(NSRange, NSParagraphStyle)] = []
            var at = 0
            while at < text.length {
                let paragraph = text.paragraphRange(for: NSRange(location: at, length: 0))
                at = paragraph.upperBound
                guard
                    let style = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil)
                        as? NSParagraphStyle,
                    style.textBlocks.isEmpty,
                    storage.attribute(.folioCentered, at: paragraph.location, effectiveRange: nil) == nil
                else { continue }
                let isWide = storage.attribute(.folioWide, at: paragraph.location, effectiveRange: nil) != nil
                let moved = style.with { copy in
                    copy.headIndent += delta
                    copy.firstLineHeadIndent += delta
                    if !isWide { copy.tailIndent -= delta }
                    copy.tabStops = style.tabStops.map {
                        NSTextTab(textAlignment: $0.alignment, location: $0.location + delta, options: $0.options)
                    }
                }
                changes.append((paragraph, moved))
            }
            storage.beginEditing()
            for (range, style) in changes { storage.addAttribute(.paragraphStyle, value: style, range: range) }
            storage.endEditing()
        }
        // A table is at least as wide as the text (edge to edge with it), and as wide as its content
        // needs up to the window; a table wider than the text is centred in the window.
        let column = min(containerWidth, self.column)
        for table in model.tables {
            let wanted = min(max(table.natural, column), containerWidth)
            // Never 0: a spacer of no width is left to the table's automatic layout, which gives it some.
            let margin = max(1, min(side, (containerWidth - wanted) / 2))
            let width = min(wanted, containerWidth - margin)
            guard table.applied != (margin, width) else { continue }
            table.applied = (margin, width)
            table.grid.setContentWidth(margin + width, type: .absoluteValueType)
            for block in table.spacers { block.setValue(margin, type: .absoluteValueType, for: .width) }
            textView.layoutManager?.invalidateLayout(
                forCharacterRange: storage.fullRange,
                actualCharacterRange: nil
            )
        }
    }

    // MARK: pictures

    /// Asks for each picture of the text that is not here yet.
    private func loadPictures() {
        guard let storage = textView.textStorage else { return }
        storage.enumerateAttribute(.folioAsset, in: storage.fullRange) { value, _, _ in
            guard let asset = value as? PreviewAsset, requested.insert(asset.key).inserted else { return }
            Task { @MainActor [weak self] in
                if let image = await asset.load(dark: self?.isDark ?? false) {
                    self?.pictures[asset.key] = image
                } else {
                    // Not had (no network, a missing file): the next time the text is read it is asked for again.
                    self?.requested.remove(asset.key)
                    guard let image = asset.placeholder() else { return }
                    self?.stand[asset.key] = image
                }
                self?.fitPictures()
                self?.relayout()
                self?.reportAnchors()
            }
        }
    }

    // MARK: code colours

    /// Asks the page about each block of code that has a language and has not been asked about.
    private func loadHighlights() {
        guard let storage = textView.textStorage else { return }
        storage.enumerateAttribute(.folioCode, in: storage.fullRange) { value, _, _ in
            guard let code = value as? PreviewCode, highlightRequested.insert(code.key).inserted else { return }
            Task { @MainActor [weak self] in
                let answer = await DiagramPage.shared.highlight(code.code, language: code.language)
                self?.tokens[code.key] = answer
                self?.applyHighlights()
            }
        }
    }

    /// Colours the code in the text with what the page said. Only whole blocks are touched: a
    /// block that something was put into (a suggestion's preview) is left plain.
    private func applyHighlights() {
        guard let storage = textView.textStorage else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.folioCode, in: storage.fullRange) { value, run, _ in
            guard let code = value as? PreviewCode, let found = tokens[code.key],
                run.length == (code.code as NSString).length
            else {
                return
            }
            for token in found where token.range.upperBound <= run.length {
                guard let color = SyntaxColors.color(for: token.scope) else { continue }
                storage.addAttribute(
                    .foregroundColor,
                    value: color,
                    range: token.range.shifted(by: run.location)
                )
            }
        }
        storage.endEditing()
    }

    /// Gives each loaded picture its size: its own, or the width of the text.
    private func fitPictures() {
        guard let storage = textView.textStorage, let layoutManager = textView.layoutManager,
            let container = textView.textContainer
        else {
            return
        }
        let whole = max(100, containerWidth > 0 ? containerWidth : container.size.width)
        storage.enumerateAttribute(.folioAsset, in: storage.fullRange) { value, range, _ in
            guard let asset = value as? PreviewAsset, let image = pictures[asset.key] ?? stand[asset.key],
                image.size.width > 0,
                let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil)
                    as? NSTextAttachment
            else { return }
            // A picture in a block of its own may be wider than the text; one in a sentence is not.
            let wide = storage.attribute(.folioWide, at: range.location, effectiveRange: nil) != nil
            let centered = storage.attribute(.folioCentered, at: range.location, effectiveRange: nil) != nil
            let available = centered ? whole : (wide ? whole - side : min(whole, column))
            // A diagram fills the window: up to twice its size and 800 points tall
            // when it is smaller, and the width of the window when it is larger. Images are only enlarged
            // with the text (`AppConfig.textZoom`).
            let zoom = AppConfig.textZoom
            let grow = centered && !asset.key.hasPrefix("image:") ? max(1, min(2, 800 / max(1, image.size.height))) : 1
            let scale =
                asset.width.map { $0 * zoom / image.size.width } ?? min(grow * zoom, available / image.size.width)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            if attachment.image !== image {
                attachment.image = image
                // Same size, other picture (a diagram drawn again): the text view has to paint it again.
                layoutManager.invalidateDisplay(forCharacterRange: range)
                textView.needsDisplay = true
            }
            if attachment.bounds.size != size {
                attachment.bounds = NSRect(origin: .zero, size: size)
                layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
        }
    }

    /// The picture of a kind that has loaded (`"mermaid:"`), for the self-test.
    func picture(_ kind: String) -> NSImage? {
        pictures.first { $0.key.hasPrefix(kind) }?.value
    }

    /// Every picture of a kind that has loaded, for the self-test.
    func pictures(_ kind: String) -> [NSImage] {
        pictures.filter { $0.key.hasPrefix(kind) }.map(\.value)
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Diagrams are drawn in a look, so a change of appearance draws them again.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawDiagramsAgain()
    }

    /// The theme changed (Folio ▸ Settings…): diagrams are drawn in it again; the text and code take
    /// its colours when they are drawn again.
    func themeChanged() {
        textView.needsDisplay = true
        drawDiagramsAgain()
    }

    /// The text's zoom changed (View ▸ Bigger Text…): the text is built again at the new size, and the cards follow it.
    func zoomChanged() {
        guard document != nil else { return }
        // The column is wider or narrower now, so the text is that much further in from the sides.
        side = max(0, (containerWidth - column) / 2)
        textView.columnInset = side
        setMarkdown(markdown)
        rebuild()
    }

    private func drawDiagramsAgain() {
        let drawn = requested.filter { $0.hasPrefix("mermaid:") }
        guard !drawn.isEmpty else { return }
        requested.subtract(drawn)
        loadPictures()
    }

    /// Forgets the pictures and code colours of text that is gone: a long session of edits to a diagram
    /// would keep every version of it.
    private func pruneCaches() {
        guard let storage = textView.textStorage else { return }
        let whole = storage.fullRange
        var assets = Set<String>()
        var codes = Set<String>()
        storage.enumerateAttribute(.folioAsset, in: whole) { value, _, _ in
            if let asset = value as? PreviewAsset { assets.insert(asset.key) }
        }
        storage.enumerateAttribute(.folioCode, in: whole) { value, _, _ in
            if let code = value as? PreviewCode { codes.insert(code.key) }
        }
        requested.formIntersection(assets)
        pictures = pictures.filter { assets.contains($0.key) }
        stand = stand.filter { assets.contains($0.key) }
        highlightRequested.formIntersection(codes)
        tokens = tokens.filter { codes.contains($0.key) }
    }

    private func contentHeight(minHeight: CGFloat) -> CGFloat {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else {
            return minHeight
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container).maxY
        // Room under the last line to scroll past.
        return max(minHeight, ceil(used + 2 * Self.insets.height + 16))
    }

    private func relayout() {
        guard lastLayoutWidth > 0 else { return }
        let before = frame.height
        let height = contentHeight(minHeight: 0)
        guard abs(height - before) > 0.5 else { return }
        textView.frame.size.height = height
        frame.size.height = height
        onHeightChange?(height)
    }

    // MARK: annotations on the text

    func animateMarks(arriving: Set<String>, leaving: Set<String>) {
        marks.begin(
            arriving: arriving,
            leaving: pending.filter { leaving.contains($0.id) }.compactMap { annotation in
                ranges[annotation.id].map { (annotation, $0) }
            }
        )
    }

    func annotationsChanged(_ pending: [Annotation]) {
        self.pending = pending
        rebuild()
    }

    /// Anchors the pending annotations in the file, puts the preview of suggestions into the text,
    /// and draws the marks. The text itself is only touched when a suggestion's preview changed.
    private func rebuild() {
        sourceRanges = TextSurface.anchor(pending, in: markdown)
        var inserts: [Ghost] = []
        for annotation in pending {
            guard let range = sourceRanges[annotation.id], let replacement = annotation.replacement,
                !replacement.isEmpty
            else { continue }
            // The words a suggestion would put in: in the green of an addition, slightly heavier than the text, with no
            // tint behind (a tint in the accent is the selection).
            let tint = AnnotationStyle.added
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: PreviewBuilder.bodySize * AppConfig.textZoom, weight: .medium),
                .foregroundColor: tint,
                .folioGhost: annotation.id,
            ]
            switch annotation.kind {
            case .replace:
                guard let end = base.displayLocation(forSource: range.upperBound, end: true) else { continue }
                attributes[.paragraphStyle] = ghostStyle(at: end)
                inserts.append(
                    Ghost(
                        location: end,
                        id: annotation.id,
                        text: NSAttributedString(string: replacement, attributes: attributes)
                    )
                )
            case .insert:
                guard let at = base.displayLocation(forSource: range.location, end: true) else { continue }
                attributes[.paragraphStyle] = ghostStyle(at: at)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = tint
                inserts.append(
                    Ghost(
                        location: at,
                        id: annotation.id,
                        text: NSAttributedString(string: replacement, attributes: attributes)
                    )
                )
            default: break
            }
        }
        let open = openRuns()
        inserts += open.ghosts
        inserts.sort { $0.location > $1.location }
        let signature =
            inserts.map { "\($0.id)@\($0.location):\($0.text.string)" } + open.marks.map { "mark@\($0.range)" }
        if signature != ghosts {
            ghosts = signature
            var built = base
            // `text` is a reference: without a copy the previews would be written into `base` and stay there.
            built.text = NSMutableAttributedString(attributedString: base.text)
            // Before the previews go in, so that the ranges are those of `base`.
            for mark in open.marks where mark.range.upperBound <= built.text.length {
                built.text.addAttributes(mark.attributes, range: mark.range)
            }
            for insert in inserts { built.insertGhost(insert.text, at: insert.location) }
            model = built
            let selection = textView.selectedRange()
            rebuilding = true
            // The previews moved the rows: the room moves with them rather than going, which would move
            // the text being read by the cards above it.
            let old = ghostRanges.values.sorted { $0.location < $1.location }
            room.shift { key in
                var removed = 0
                for range in old {
                    if key >= range.upperBound {
                        removed += range.length
                        continue
                    }
                    if key >= range.location { removed += key - range.location + 1 }
                    break
                }
                let source = key - removed
                return source + inserts.filter { $0.location <= source }.reduce(0) { $0 + $1.text.length }
            }
            textView.textStorage?.setAttributedString(model.text)
            textView.setSelectedRange(NSIntersectionRange(selection, model.text.fullRange))
            rebuilding = false
            appliedSide = 0
            applyColumn()
            applyHighlights()
            fitPictures()
            relayout()
        }
        ghostRanges = [:]
        model.text.enumerateAttribute(.folioGhost, in: model.text.fullRange) { value, range, _ in
            if let id = value as? String { ghostRanges[id] = range }
        }
        startOpening()
        ranges = [:]
        for annotation in pending {
            guard let range = sourceRanges[annotation.id] else { continue }
            if range.length == 0 {
                // A point (an insertion): where its preview starts.
                if let at = ghostRanges[annotation.id]?.location
                    ?? model.displayLocation(forSource: range.location, end: true)
                {
                    ranges[annotation.id] = NSRange(location: at, length: 0)
                }
            } else if let shown = model.displayRange(forSource: range) {
                ranges[annotation.id] = shown
            }
        }
        updateChanges()
        applyMarks()
        reportAnchors()
        reportSelection()
    }

    // MARK: opening a change

    /// The runs that are open as of the last rebuild, and when each of those still opening started.
    private var shownOpen: Set<Int> = []
    private var opening: [Int: TimeInterval] = [:]

    /// A run that was just opened starts shut: the words taken out take no room yet, are not seen, and have no strike.
    /// They come in beats (`ChangeOpening`) on the window's clock; one that was open stays as it is.
    private func startOpening() {
        let arrived = openChanges.subtracting(shownOpen)
        shownOpen = openChanges
        opening = opening.filter { openChanges.contains($0.key) }
        if let clock = motionClock, !arrived.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let start = clock.run(self) { [weak self] in self?.stepOpening() ?? false }
            for id in arrived { opening[id] = start }
        }
        styleOpening()
    }

    private func stepOpening() -> Bool {
        styleOpening()
        relayout()
        reportAnchors()
        reportChanges()
        return !opening.isEmpty
    }

    /// Sets how the runs that are opening look at this moment: the old words (how visible they are, and how strongly
    /// the strike is drawn) and the new ones (how far they have taken their green). The old words keep their room from
    /// the start: they come into view where they are.
    private func styleOpening() {
        guard let clock = motionClock, let storage = textView.textStorage, !opening.isEmpty else { return }
        storage.beginEditing()
        // How far each run is through opening, each part from 0 to 1.
        struct Beat {
            var words = 1.0
            var strike = 1.0
            var added = 1.0
        }
        var beats: [Int: Beat] = [:]
        for (id, start) in opening {
            let elapsed = clock.now - start
            if elapsed >= ChangeOpening.length {
                opening[id] = nil
                beats[id] = Beat()
            } else {
                beats[id] = Beat(
                    words: ChangeOpening.words(elapsed),
                    strike: ChangeOpening.strike(elapsed),
                    added: ChangeOpening.added(elapsed)
                )
            }
        }
        for (id, beat) in beats {
            for (key, range) in ghostRanges
            where key.hasPrefix("change:\(id):") && range.upperBound <= storage.length && range.length > 0 {
                storage.addAttributes(
                    [
                        .foregroundColor: NSColor.labelColor.withAlphaComponent(0.5 * beat.words),
                        .strikethroughColor: AnnotationStyle.removed.withAlphaComponent(0.75 * beat.strike),
                    ],
                    range: range
                )
            }
        }
        storage.enumerateAttribute(.folioAdded, in: storage.fullRange) { value, range, _ in
            guard let id = value as? Int, let beat = beats[id] else { return }
            let plain = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
            let green = AnnotationStyle.added.usingColorSpace(.sRGB) ?? AnnotationStyle.added
            storage.addAttribute(
                .foregroundColor,
                value: plain.blended(withFraction: CGFloat(beat.added), of: green) ?? green,
                range: range
            )
            storage.addAttribute(
                .underlineColor,
                value: AnnotationStyle.added.withAlphaComponent(0.5 * CGFloat(beat.added)),
                range: range
            )
        }
        storage.endEditing()
    }

    /// The paragraph style for a suggestion's preview put in at `location`: that of the paragraph it goes into,
    /// so that the paragraphs a long suggestion adds are in the text column too (a paragraph with no style
    /// of its own runs from one side of the window to the other).
    private func ghostStyle(at location: Int) -> NSParagraphStyle? {
        let length = base.text.length
        guard length > 0 else { return nil }
        // The paragraph the text goes into: the one before the position, unless it is at the start of one.
        let text = base.text.string as NSString
        let index =
            location > 0 && text.character(at: location - 1) != NSString.lineBreak
            ? location - 1 : min(location, length - 1)
        let style = base.text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
        // A paragraph that starts inside the preview has no list marker to hang.
        return style?.with { $0.firstLineHeadIndent = $0.headIndent }
    }

    /// Draws each annotation over its text without touching the text; with `changedOnly` (the marks moving),
    /// only where they changed.
    private func applyMarks(changedOnly: Bool = false) {
        let pendingText = pendingRange.flatMap {
            model.displayRange(forSource: NSRange(location: $0.from, length: $0.to - $0.from))
        }
        let drawn = marks.marks(pending: pending, ranges: ranges)
        // The green text a suggestion would put in is deeper for the annotation in focus or under the mouse.
        var ghosts: [(range: NSRange, alpha: CGFloat)] = []
        for (id, level) in drawn.emphasis where level > 0.01 {
            guard let ghost = ghostRanges[id], ghost.upperBound <= textView.textStorage?.length ?? 0 else { continue }
            ghosts.append((range: ghost, alpha: 0.3 * level))
        }
        TextSurface.applyMarks(
            in: textView,
            painter: painter,
            changedOnly: changedOnly,
            pending: drawn.pending,
            ranges: drawn.ranges,
            pendingRange: pendingText,
            emphasis: drawn.emphasis,
            strength: drawn.strength,
            ghosts: ghosts
        )
    }

    // MARK: reports

    private func reportAnchors() {
        guard !rebuilding else { return }
        let anchors: [AnchorRect] = pending.compactMap { annotation in
            guard let range = ranges[annotation.id], let spot = TextSurface.position(of: range.location, in: textView)
            else { return nil }
            // A suggestion's preview follows its text, so the inline card goes under the preview's last line.
            let last = max(range.location, max(range.upperBound, ghostRanges[annotation.id]?.upperBound ?? 0) - 1)
            return AnchorRect(
                id: annotation.id,
                from: sourceRanges[annotation.id]?.location ?? range.location,
                top: spot.top,
                bottom: spot.bottom,
                left: spot.left,
                row: row(display: last)
            )
        }
        onAnchors?(anchors)
        reportChanges()
    }

    private func reportSelection() {
        guard !rebuilding else { return }
        let range = textView.selectedRange()
        guard let inFile = model.sourceRange(forDisplay: range) else {
            onSelection?(nil)
            return
        }
        onSelection?(TextSurface.selection(in: textView, displayRange: range, fileRange: inFile, document: markdown))
    }

    /// The links into Folio in the text, each with how it stands now.
    private func currentLinkSignature() -> [String] {
        var found: [String] = []
        base.text.enumerateAttribute(.folioLink, in: base.text.fullRange) { value, range, _ in
            guard let url = value as? URL else { return }
            found.append("\(range.location):\(url.absoluteString):\(linkState(url))")
        }
        return found
    }

    /// Draws the links again when one went live or dead: a file came or went in the wiki, a branch was
    /// checked out. The text is rebuilt only then.
    func refreshLinks() {
        guard currentLinkSignature() != linkSignature else { return }
        let selection = textView.selectedRange()
        setMarkdown(markdown)
        rebuild()
        textView.setSelectedRange(
            NSIntersectionRange(selection, NSRange(location: 0, length: textView.textStorage?.length ?? 0))
        )
    }

    /// A click on a character: the annotation there (or its suggested text) takes the focus, or none.
    private func clicked(at index: Int?) {
        // A link into Folio opens when it is live; a dead one says why when the mouse rests on it.
        if let index, let storage = textView.textStorage, index < storage.length,
            let url = storage.attribute(.folioLink, at: index, effectiveRange: nil) as? URL
        {
            if case .live = linkState(url) { onLink(url) }
            return
        }
        guard let index else {
            onFocus?(nil)
            return
        }
        let suggested = pending.first { annotation in
            guard let ghost = ghostRanges[annotation.id] else { return false }
            return index >= ghost.location && index < ghost.upperBound
        }?.id
        onFocus?(TextSurface.annotation(at: index, in: pending, ranges: ranges) ?? suggested)
    }

    /// The mouse is over a character (or none): the annotation there, or its suggested text.
    private func hovered(at index: Int?) {
        onHover?(annotation(hovering: index))
    }

    private func annotation(hovering index: Int?) -> String? {
        guard let index else { return nil }
        let suggested = pending.first { annotation in
            guard let ghost = ghostRanges[annotation.id] else { return false }
            return index >= ghost.location && index < ghost.upperBound
        }?.id
        return TextSurface.annotation(at: index, in: pending, ranges: ranges, strict: true) ?? suggested
    }

    func annotationUnderMouse() -> String? {
        guard let window else { return nil }
        return annotation(
            hovering: TextSurface.character(
                at: textView.convert(window.mouseLocationOutsideOfEventStream, from: nil),
                in: textView
            )
        )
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
        guard let inFile = TextSurface.anchorPassage(text: text, before: before, in: markdown),
            let shown = model.displayRange(forSource: inFile),
            let spot = TextSurface.position(of: shown.location, in: textView)
        else { return nil }
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(shown)
        return (spot.top, spot.bottom)
    }

    /// Puts the caret where the file's `offset` is shown (or the next shown character), and says where that is.
    func select(offset: Int) -> (top: Double, bottom: Double)? {
        guard let shown = model.displayLocation(forSource: offset, end: false),
            let spot = TextSurface.position(of: shown, in: textView)
        else { return nil }
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: shown, length: 0))
        return (spot.top, spot.bottom)
    }

    func flush() {}

    // MARK: inline cards

    func row(at index: Int) -> CardLayout.Row? {
        model.displayLocation(forSource: index, end: false).flatMap { row(display: $0) }
    }

    func row(again row: CardLayout.Row) -> CardLayout.Row? {
        self.row(display: row.end)
    }

    /// The row of the character at `index` on screen (`PreviewText.row`). Below a painted block, the
    /// cards clear its paint (`PreviewTextView.drawBackground` pads it by 10).
    private func row(display index: Int) -> CardLayout.Row? {
        guard let storage = textView.textStorage, let found = PreviewText.row(at: index, in: storage) else {
            return nil
        }
        return TextSurface.row(ending: found.end, in: textView, room: room, below: found.painted ? 10 : 0)
    }

    func setInlineRoom(_ new: [Int: CGFloat]) -> Bool {
        guard room.set(new, in: textView) else { return false }
        relayout()
        textView.needsDisplay = true
        reportAnchors()
        return true
    }

    func lineMark(at y: CGFloat) -> (index: Int, top: CGFloat)? {
        TextSurface.mark(at: y, in: textView)
    }

    func lineTop(of index: Int) -> CGFloat? {
        TextSurface.position(of: index, in: textView).map { CGFloat($0.top) }
    }

    var inlineColumn: (left: CGFloat, width: CGFloat) {
        (textView.frame.minX + Self.insets.width + side, max(100, containerWidth - 2 * side))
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
}

extension PreviewView {
    /// Selects the next (or previous) match of `text` in what is on screen, wrapping round. Returns whether there is
    /// one. A match in the preview of a suggestion is text that is not in the file: it is skipped.
    @discardableResult
    func find(_ text: String, backwards: Bool) -> Bool {
        TextSurface.find(text, backwards: backwards, in: textView) { [model] range in
            var ghost = false
            let shown = NSIntersectionRange(range, model.text.fullRange)
            model.text.enumerateAttribute(.folioGhost, in: shown) { value, _, _ in
                if value != nil { ghost = true }
            }
            return ghost
        }
    }
}

extension PreviewView: NSTextViewDelegate {
    func textViewDidChangeSelection(_ notification: Notification) {
        reportSelection()
    }
}

extension PreviewView {
    /// A click on a link the text view would hand to the system: web addresses and mail go on, a link to
    /// another file (no scheme, so macOS answers -50) is the window's to follow.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url, url.scheme == nil || url.isFileURL else { return false }
        onFileLink(url)
        return true
    }
}
