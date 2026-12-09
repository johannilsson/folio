import AppKit
import FolioKit

/// The window's annotation UI: the cards in the comments pane (or, when the pane is closed, the one
/// card that opens next to the text, or every card in the text under its row), the Comment button over a selection, the form for a new
/// comment, the toast, and the keyboard shortcuts. The text itself is shown by a surface (the
/// preview or the source); it draws the highlights and tells this where each annotation is, what
/// is selected and what was clicked. Everything the reader does with an annotation happens here.
@MainActor
final class AnnotationController {
    private unowned let owner: EditorWindowController
    private let host: EditorScrollView
    private var store: AnnotationStore

    /// The surface that is showing: the preview or the source.
    private(set) var surface: AnnotationSurface
    let source: SourceEditorView
    let preview: PreviewView
    /// The pending annotations may have changed (the toolbar shows how many).
    var onPendingChange: (() -> Void)?

    // What the surface reported.
    private(set) var anchors: [String: AnchorRect] = [:]
    /// False until the surface has anchored the annotations of this file: nothing is "not found" before that.
    private(set) var anchorsKnown = false
    private(set) var selection: SelectionInfo?

    private(set) var focusedID: String? {
        didSet { if let focusedID { lastFocusedID = focusedID } }
    }
    /// The last annotation in focus, where ⌃J/⌃K carry on from when nothing is: after a card was
    /// collapsed (which takes its focus) or Esc.
    private var lastFocusedID: String?
    /// The inline cards the reader collapsed, kept while the window is open (any file, any mode). One in
    /// focus shows open, as a peek, and folds again when the focus moves on, unless the reader did
    /// something with it (a reply typed or sent, the comment edited) or opened it for good (Expand).
    private(set) var collapsed: Set<String> = []
    /// Inline cards opening or folding: the height they are drawn at moves from `from` to their new one
    /// over `foldDuration`, and the room in the text with it. A folding card keeps its full content
    /// until it is down to one line.
    private var folds: [String: (from: CGFloat, start: Date, collapsing: Bool)] = [:]
    private var foldTimer: Timer?
    private static let foldDuration: TimeInterval = 0.2
    /// The file's annotations as they were last seen, to tell what an action or an agent changed (`CardMotion.changes`).
    private var seen: [Annotation] = []
    /// Annotations being accepted here: their words go from the text before the store hears they are resolved.
    private var accepting: Set<String> = []
    /// Cards coming in (from nothing, fading in) or growing (a reply arrived): the height they are drawn at
    /// moves from `from` to their full one over `CardMotion.duration`, and the cards and text after them with it.
    private var grows: [String: (from: CGFloat, start: Date, fades: Bool)] = [:]
    /// The cards of annotations that went: they fade out and close up, then are taken away.
    private var leaving: [String: Leaving] = [:]
    private struct Leaving {
        let view: AnnotationCardView
        /// Where its text was, which it stays beside while it closes up.
        let anchor: AnchorRect?
        let from: CGFloat
        let start: Date
        /// False: it fades where it is, without closing up (an accepted inline card: the text under it changes anyway).
        let closes: Bool
    }
    /// Replies that arrived, by how many entries their card had before: they fade in once the card shows them.
    private var newReplies: [String: Int] = [:]
    /// The height of the form whose comment is being posted, while it is.
    private var postedFrom: CGFloat?
    private var motionTimer: Timer?
    /// The annotation under the mouse, in the text or as a card.
    private var hoveredID: String?
    private(set) var cards: [String: AnnotationCardView] = [:]
    private let adder = CommentAdderView()
    private let toast = ToastView()
    private(set) var form: NewCommentView?
    private var formSelection: SelectionInfo?

    // The window owns the mode and whether the comments pane is open; this follows it (`refreshMode`).
    var mode: EditorMode { owner.mode }
    var commentsOn: Bool { owner.commentsOn }
    var sourceOn: Bool { mode == .source }

    private var cardWidth: CGFloat { AnnotationStyle.cardWidth }
    var paneShown: Bool { commentsOn }
    /// With the pane closed, every card sits in the text under its row (View ▸ Comments Inline).
    var inlineShown: Bool { !commentsOn && owner.commentsInline }

    init(owner: EditorWindowController, host: EditorScrollView, store: AnnotationStore, source: SourceEditorView, preview: PreviewView) {
        self.owner = owner
        self.host = host
        self.store = store
        self.source = source
        self.preview = preview
        surface = preview
        host.floatingHost.addSubview(adder)
        adder.onClick = { [weak self] in self?.startForm() }
        host.onPaneLayout = { [weak self] in self?.layout() }
        host.onScroll = { [weak self] in self?.refreshHover() }
        listen(to: source)
        listen(to: preview)
        attach(store)
        refresh()
    }

    /// Takes a surface's reports, while it is the one showing: the preview keeps reporting from
    /// behind the source, and those reports are not about what is on screen.
    private func listen(to candidate: AnnotationSurface) {
        candidate.onAnchors = { [weak self, weak candidate] list in
            if let self, let candidate, candidate === surface { anchorsChanged(list) }
        }
        candidate.onSelection = { [weak self, weak candidate] selection in
            if let self, let candidate, candidate === surface { selectionChanged(selection) }
        }
        candidate.onFocus = { [weak self, weak candidate] id in
            if let self, let candidate, candidate === surface { focus(id) }
        }
        candidate.onHover = { [weak self, weak candidate] id in
            // The text view keeps reporting the mouse while it is over a card in front of it: the card wins.
            if let self, let candidate, candidate === surface { hover(cards.values.first { $0.isHovered }?.annotation.id ?? id) }
        }
        candidate.onPointer = { [weak self, weak candidate] in
            if let self, let candidate, candidate === surface { pointerDown() }
        }
    }

    // MARK: following the window

    /// The window showed the preview or the source, or opened or closed the pane.
    func refreshMode() {
        let showing: AnnotationSurface = sourceOn ? source : preview
        let modeChanged = showing !== surface
        if modeChanged {
            // What the other surface reported is not about what is on screen now.
            cancelForm()
            stopMotion()
            let previous = surface
            surface = showing
            // The other surface keeps no room for cards it does not show; what it reports now is not listened to.
            _ = previous.setInlineRoom([:])
            anchors = [:]
            anchorsKnown = false
            selection = nil
            focusedID = nil
            hoveredID = nil
        }
        host.setPane(open: paneShown)
        if modeChanged {
            attach(store)
            // The preview re-reads the file and anchors on its own; the source anchors what it was given.
        }
        refresh()
    }

    /// Another file is on screen (a set's sidebar): nothing of the last one carries over.
    func fileChanged(store newStore: AnnotationStore) {
        store.onChange = nil
        cancelForm()
        stopMotion()
        for card in cards.values { card.removeFromSuperview() }
        cards = [:]
        anchors = [:]
        anchorsKnown = false
        selection = nil
        focusedID = nil
        hoveredID = nil
        toast.hide()
        attach(newStore)
        refresh()
    }

    private func attach(_ store: AnnotationStore) {
        self.store = store
        seen = store.annotations
        store.onChange = { [weak self] in self?.storeChanged() }
        store.onError = { [weak self] error in self?.fail(error) }
        // In the source an action is one step of the text view's history, with the typing.
        store.undoManagerSource = { [weak self] in
            guard let self, mode == .source else { return nil }
            return source.textView.undoManager
        }
        surface.annotationsChanged(store.pending)
    }

    // MARK: from the page

    private func anchorsChanged(_ list: [AnchorRect]) {
        let latest = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard latest != anchors || !anchorsKnown else { return }
        let lost = anchorsKnown
            ? CardMotion.lostAnchors(before: Set(anchors.keys), after: Set(latest.keys), pending: Set(store.pending.map(\.id)), accepting: accepting)
            : []
        anchors = latest
        anchorsKnown = true
        refresh()
        // Text that was edited or accepted away took an annotation's words with it: its card says so
        // (parked, "Not found in document"), shakes once, and the toast says it too, as the card may be out of sight.
        guard !lost.isEmpty else { return }
        for id in lost { cards[id]?.flagLost() }
        showToast(CardMotion.lostMessage(lost.count))
    }

    private func selectionChanged(_ latest: SelectionInfo?) {
        selection = latest
        updateAdder()
    }

    /// The annotation clicked in the text, or nil for a click on plain text.
    private func focus(_ id: String?) {
        guard id != focusedID else { return }
        focusedID = id
        refresh()
    }

    /// The Collapse button of an inline card, or View ▸ Collapse Comment: it folds, and the focus goes
    /// if it had it (a card in focus shows open).
    private func collapse(_ id: String) {
        collapsed.insert(id)
        if focusedID == id { focusedID = nil }
        refresh()
    }

    /// The reader did something with a card (typed a reply, sent one, edited the comment), or opened it
    /// for good (View ▸ Expand Comment): it stays open when the focus moves on.
    private func keepOpen(_ id: String) {
        guard collapsed.remove(id) != nil else { return }
        refresh()
    }

    /// Whether an inline card shows collapsed: collapsed by the reader and not being looked at.
    private func showsCollapsed(_ id: String) -> Bool {
        inlineShown && collapsed.contains(id) && id != focusedID
    }

    /// View ▸ Collapse Comment and Expand Comment: the inline card in focus.
    func collapseFocused() {
        if let focusedID { collapse(focusedID) }
    }

    func expandFocused() {
        if let focusedID { keepOpen(focusedID) }
    }

    /// Whether Collapse Comment and Expand Comment have a card to act on.
    var canFoldFocused: Bool { inlineShown && focusedID != nil }

    /// View ▸ Collapse All Comments / Expand All Comments: every inline card folds to one line, or opens.
    func setAllCollapsed(_ fold: Bool) {
        collapsed = fold ? Set(store.pending.map(\.id)) : []
        if fold { focusedID = nil }
        refresh()
    }

    /// Esc in a card's reply field: the focus is dropped and the keyboard goes back to the text.
    /// What was typed stays in the card.
    private func blur() {
        focusedID = nil
        refresh()
        surface.focusText()
    }

    /// Reads what is under the mouse now. Scrolling and relayout move cards and text under a still
    /// mouse without telling anyone it left, so the hover is worked out again rather than trusted.
    private func refreshHover() {
        for card in cards.values { card.syncHover() }
        hover(cards.values.first { $0.isHovered }?.annotation.id ?? surface.annotationUnderMouse())
    }

    /// The mouse is over an annotation's text or its card (nil: neither). The two are drawn as one:
    /// the text stronger, the card with its buttons.
    private func hover(_ id: String?) {
        guard id != hoveredID else { return }
        hoveredID = id
        for card in cards.values { card.isLinked = card.annotation.id == id }
        surface.emphasized = Set([focusedID, hoveredID].compactMap { $0 })
    }

    /// A click in the page, before the page acts on it: what is open over the text closes.
    private func pointerDown() {
        cancelForm()
        if !paneShown, focusedID != nil {
            focusedID = nil
            refresh()
        }
    }

    // MARK: layout

    /// The annotations themselves changed (an action here, or someone writing the sidecar): the
    /// surface learns of it (the source anchors them), and the cards follow.
    private func storeChanged() {
        let changes = CardMotion.changes(from: seen, to: store.annotations)
        seen = store.annotations
        if !changes.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { begin(changes) }
        surface.annotationsChanged(store.pending)
        refresh()
        onPendingChange?()
    }

    /// Something about the layout or the anchors changed: update the cards, then place everything.
    func refresh() {
        let pending = store.pending
        let ids = Set(pending.map(\.id))
        for (id, card) in cards where !ids.contains(id) {
            card.removeFromSuperview()
            cards[id] = nil
        }
        if let focusedID, !ids.contains(focusedID) { self.focusedID = nil }
        // A card that goes away under the mouse never says the mouse left it.
        if let hoveredID, !ids.contains(hoveredID) { self.hoveredID = nil }
        for annotation in pending {
            let card = cards[annotation.id] ?? makeCard(annotation)
            card.update(annotation)
            card.references = owner.references(for: annotation.id)
            card.tags = owner.openTags
            card.items = owner.openItems(for: annotation.id)
            card.isFocused = annotation.id == focusedID
            card.isUnanchored = anchorsKnown && anchors[annotation.id] == nil
            card.isInline = inlineShown
            let collapse = showsCollapsed(annotation.id)
            if collapse != card.isCollapsed, folds[annotation.id] == nil, card.isInline, card.superview === host.floatingHost,
               card.frame.height > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                folds[annotation.id] = (card.frame.height, Date(), collapse)
                startFolding()
            }
            card.isCollapsed = collapse && folds[annotation.id]?.collapsing != true
            if let grow = grows[annotation.id], grow.fades {
                card.motionAlpha = CGFloat(CardMotion.eased(CardMotion.progress(since: grow.start, now: Date())))
            }
            // Last, after anything that builds the card again: the new replies' views are the ones that stay.
            if let count = newReplies.removeValue(forKey: annotation.id) { card.fadeInEntries(from: count) }
        }
        surface.emphasized = Set([focusedID, hoveredID].compactMap { $0 })
        layout()
    }

    private func makeCard(_ annotation: Annotation) -> AnnotationCardView {
        let card = AnnotationCardView(annotation: annotation)
        card.handlers = AnnotationCardHandlers(
            focus: { [weak self] id in self?.focus(id) },
            hover: { [weak self] id, inside in self?.hover(inside ? id : nil) },
            blur: { [weak self] in self?.blur() },
            accept: { [weak self] id in self?.accept(id) },
            resolve: { [weak self] id in self?.resolve(id) },
            saveEdit: { [weak self] id, text in self?.saveEdit(id, text) ?? false },
            reply: { [weak self] id, text in self?.reply(id, text) ?? false },
            collapse: { [weak self] id in self?.collapse(id) },
            keepOpen: { [weak self] id in self?.keepOpen(id) },
            relayout: { [weak self] in self?.layout() },
            openReference: { [weak self] backlink in self?.owner.openReference(backlink) },
            tickItem: { [weak self] entry in self?.owner.tickOpenItem(entry) }
        )
        cards[annotation.id] = card
        return card
    }

    /// Places the pane, the inline cards or the open card, the form and the Comment button.
    func layout() {
        let pending = store.pending
        if !inlineShown || host.paneWidth > 0 {
            folds = [:]
            for card in cards.values { card.drawnHeight = nil }
            setRoom([:])
        }
        if paneShown || host.paneWidth > 0 {
            var items: [AnnotationGutterView.Item] = []
            for annotation in pending {
                guard let card = cards[annotation.id] else { continue }
                card.isFloating = false
                let full = card.layoutContent(width: cardWidth)
                card.drawnHeight = grownHeight(annotation.id, full: full)
                let anchor = anchors[annotation.id]
                // Not found in the document: parked after the text.
                items.append(.init(view: card, anchor: anchor.map { CardLayout.Anchor(top: CGFloat($0.top), order: $0.from) }))
            }
            // Cards that went close up where they were, and the cards below move up with them.
            for gone in leaving.values where gone.closes {
                gone.view.drawnHeight = leavingHeight(gone)
                items.append(.init(view: gone.view, anchor: gone.anchor.map { CardLayout.Anchor(top: CGFloat($0.top), order: $0.from) }))
            }
            if let form, let formSelection, paneShown {
                form.isFloating = false
                form.layoutContent(width: cardWidth)
                items.append(.init(view: form, anchor: CardLayout.Anchor(top: CGFloat(formSelection.top), order: formSelection.from)))
            }
            let extent = host.gutter.stack(items, end: host.contentHeight)
            host.setGutterExtent(extent > 0 ? extent + 48 : 0)
        } else if inlineShown {
            _ = host.gutter.stack([], end: host.contentHeight)
            placeInline()
        } else {
            host.setGutterExtent(0)
            _ = host.gutter.stack([], end: host.contentHeight)
            for card in cards.values where card.annotation.id != focusedID { card.removeFromSuperview() }
            placeOpenCard()
            placeFloatingForm()
        }
        updateAdder()
        refreshHover()
    }

    /// Every card under the row its text ends in, the form under the selection's, with room left in
    /// the text for them (`CardLayout.inline`). The room moves the text, so this runs again with where
    /// it is now; the second time the room is the same and the text stays.
    private func placeInline() {
        let column = surface.inlineColumn
        var views: [NSView] = []
        var items: [CardLayout.InlineCard] = []
        for annotation in store.pending {
            guard let card = cards[annotation.id] else { continue }
            card.isFloating = false
            card.drawnHeight = nil
            let full = card.layoutContent(width: column.width)
            var height = full
            if let fold = folds[annotation.id] {
                height = foldedHeight(fold, full: full)
                card.drawnHeight = height
            }
            if let grown = grownHeight(annotation.id, full: full) {
                height = grown
                card.drawnHeight = grown
            }
            let anchor = anchors[annotation.id]
            views.append(card)
            items.append(.init(row: anchor?.row, order: anchor?.from ?? Int.max, height: height, presence: presence(annotation.id)))
        }
        // Cards that went close up under their row, and the text after it closes with them.
        for gone in leaving.values where gone.closes {
            let height = leavingHeight(gone)
            gone.view.drawnHeight = height
            views.append(gone.view)
            items.append(.init(row: gone.anchor?.row, order: gone.anchor?.from ?? Int.max, height: height,
                               presence: CGFloat(1 - CardMotion.eased(CardMotion.progress(since: gone.start, now: Date())))))
        }
        if let form, let formSelection {
            form.isFloating = false
            let height = form.layoutContent(width: column.width)
            views.append(form)
            items.append(.init(row: surface.row(at: max(formSelection.from, formSelection.to - 1)), order: formSelection.from, height: height))
        }
        let laid = CardLayout.inline(items, end: host.contentHeight)
        for (index, top) in laid.placed {
            let view = views[index]
            if view.superview !== host.floatingHost { host.floatingHost.addSubview(view) }
            view.frame.origin = NSPoint(x: column.left, y: top)
        }
        host.setGutterExtent(laid.extent > 0 ? laid.extent + 48 : 0)
        // Last: the surface reports where the text went, and this is laid out again from there.
        setRoom(laid.room)
    }

    /// Leaves room in the text for the inline cards, keeping the line at the top of the window where
    /// it is: room that comes or goes above it (a card opening, the pane opening) does not move what
    /// is being read.
    private func setRoom(_ room: [Int: CGFloat]) {
        let mark = surface.lineMark(at: host.visibleDocumentRect.minY)
        guard surface.setInlineRoom(room), let mark, let top = surface.lineTop(of: mark.index) else { return }
        host.scroll(by: top - mark.top)
    }

    /// The height a card opening or folding is drawn at now, eased like the pane's slide.
    private func foldedHeight(_ fold: (from: CGFloat, start: Date, collapsing: Bool), full: CGFloat) -> CGFloat {
        let to = fold.collapsing ? AnnotationCardView.collapsedHeight : full
        let t = min(1, Date().timeIntervalSince(fold.start) / Self.foldDuration)
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        return fold.from + (to - fold.from) * CGFloat(eased)
    }

    private func startFolding() {
        guard foldTimer == nil else { return }
        foldTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.foldStep() }
        }
    }

    /// A frame of the cards opening and folding; a folding card shows its collapsed view once it is down to it.
    private func foldStep() {
        let done = folds.filter { Date().timeIntervalSince($0.value.start) >= Self.foldDuration }.map(\.key)
        for id in done {
            folds[id] = nil
            // A folded card shows its collapsed view now; `refresh` would otherwise see a card that is not
            // collapsed yet and start folding it again, for ever.
            cards[id]?.isCollapsed = showsCollapsed(id)
        }
        if folds.isEmpty {
            foldTimer?.invalidate()
            foldTimer = nil
        }
        if done.isEmpty { layout() } else { refresh() }
    }

    // MARK: coming and going

    /// Annotations came, went or got replies: their cards and marks start moving. The cards that went are
    /// taken out of `cards` now, while it is known where they were, and kept until they have faded.
    private func begin(_ changes: CardMotion.Changes) {
        let now = Date()
        // An accepted suggestion's words change: the text flashes what it put in instead (`flashAfterReload`).
        surface.animateMarks(arriving: changes.added, leaving: Set(changes.removed.filter { $0.value != .accepted }.keys))
        for (id, outcome) in changes.removed {
            guard let card = cards[id] else { continue }
            cards[id] = nil
            guard card.superview != nil, card.frame.height > 0 else {
                card.removeFromSuperview()
                continue
            }
            card.handlers = AnnotationCardHandlers()
            card.isLinked = false
            card.setAccessibilityElement(false)
            card.leavingTint = outcome == .accepted ? NSColor.systemGreen : nil
            leaving[id] = Leaving(view: card, anchor: anchors[id], from: card.frame.height, start: now,
                                  closes: !(outcome == .accepted && inlineShown))
        }
        // A comment posted from the form takes the form's place: it starts at the form's height, already there.
        for id in changes.added { grows[id] = (postedFrom ?? 0, now, postedFrom == nil) }
        for (id, count) in changes.replied {
            guard let card = cards[id], card.superview != nil else { continue }
            grows[id] = (card.frame.height, now, false)
            newReplies[id] = count
        }
        startMotion()
    }

    /// The height a card coming in or growing is drawn at now, eased; nil when it is not.
    private func grownHeight(_ id: String, full: CGFloat) -> CGFloat? {
        guard let grow = grows[id] else { return nil }
        let t = CardMotion.eased(CardMotion.progress(since: grow.start, now: Date()))
        return grow.from + (full - grow.from) * CGFloat(t)
    }

    /// How much of the room around a card in the text is there: from nothing to all of it while it comes in.
    private func presence(_ id: String) -> CGFloat {
        guard let grow = grows[id], grow.fades else { return 1 }
        return CGFloat(CardMotion.eased(CardMotion.progress(since: grow.start, now: Date())))
    }

    /// The height a card that went is drawn at now, closing up.
    private func leavingHeight(_ gone: Leaving) -> CGFloat {
        gone.from * CGFloat(1 - CardMotion.eased(CardMotion.progress(since: gone.start, now: Date())))
    }

    private func startMotion() {
        guard motionTimer == nil, !(grows.isEmpty && leaving.isEmpty) else { return }
        motionTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.motionStep() }
        }
    }

    /// A frame of the cards coming and going.
    private func motionStep() {
        let now = Date()
        for (id, grow) in grows {
            let t = CardMotion.progress(since: grow.start, now: now)
            if grow.fades { cards[id]?.motionAlpha = CGFloat(CardMotion.eased(t)) }
            if t >= 1 { grows[id] = nil }
        }
        for (id, gone) in leaving {
            let t = CardMotion.progress(since: gone.start, now: now)
            gone.view.motionAlpha = CGFloat(1 - CardMotion.eased(t))
            if t >= 1 {
                gone.view.removeFromSuperview()
                leaving[id] = nil
            }
        }
        if grows.isEmpty && leaving.isEmpty {
            motionTimer?.invalidate()
            motionTimer = nil
        }
        layout()
    }

    /// Another file or mode: what was moving is put where it ends.
    private func stopMotion() {
        motionTimer?.invalidate()
        motionTimer = nil
        for gone in leaving.values { gone.view.removeFromSuperview() }
        leaving = [:]
        grows = [:]
        newReplies = [:]
        for card in cards.values { card.motionAlpha = 1 }
    }

    /// The card of the annotation clicked in the text, next to it; flips above near the bottom.
    private func placeOpenCard() {
        guard let id = focusedID, let card = cards[id], let anchor = anchors[id] else { return }
        card.isFloating = true
        let height = card.layoutContent(width: cardWidth)
        if card.superview !== host.floatingHost { host.floatingHost.addSubview(card) }
        card.frame.origin = CardLayout.floatingOrigin(width: cardWidth, height: height, left: CGFloat(anchor.left), top: CGFloat(anchor.top),
                                                      bottom: CGFloat(anchor.bottom), visible: host.visibleDocumentRect, textWidth: host.textWidth)
    }

    private func placeFloatingForm() {
        guard let form, let formSelection else { return }
        form.isFloating = true
        let height = form.layoutContent(width: cardWidth)
        if form.superview !== host.floatingHost { host.floatingHost.addSubview(form) }
        form.frame.origin = CardLayout.floatingOrigin(width: cardWidth, height: height, left: CGFloat(formSelection.left),
                                                      top: CGFloat(formSelection.top), bottom: CGFloat(formSelection.endBottom),
                                                      visible: host.visibleDocumentRect, textWidth: host.textWidth)
    }

    // MARK: the Comment button and the form

    private func updateAdder() {
        guard let selection, form == nil, surface.hasKeyboardFocus || adder.isHidden == false else {
            adder.isHidden = true
            return
        }
        // Above the first line, centred; below it when there is no room above, near the top of the window.
        adder.frame.origin = CardLayout.adderOrigin(width: adder.frame.width, height: adder.frame.height,
                                                    left: CGFloat(selection.left), right: CGFloat(selection.right),
                                                    top: CGFloat(selection.top), bottom: CGFloat(selection.bottom),
                                                    visible: host.visibleDocumentRect, textWidth: host.textWidth)
        if adder.superview !== host.floatingHost { host.floatingHost.addSubview(adder) }
        adder.isHidden = false
    }

    /// The Comment button was pressed: open the form for the selected text.
    func startForm() {
        guard let selection, form == nil else { return }
        let view = NewCommentView()
        view.onSend = { [weak self] text in self?.submitForm(text) }
        view.onCancel = { [weak self] in self?.cancelForm(refocusPage: true) }
        view.onResize = { [weak self] in self?.layout() }
        form = view
        formSelection = selection
        adder.isHidden = true
        // Keep the text being commented on highlighted while the form is open.
        surface.setPending((selection.from, selection.to))
        layout()
        owner.window?.makeFirstResponder(view.field.textView)
    }

    private func submitForm(_ text: String) {
        guard let selection = formSelection else { return }
        postedFrom = form?.superview == nil ? nil : form?.frame.height
        defer { postedFrom = nil }
        do {
            try store.addComment(contextBefore: selection.contextBefore, target: selection.target, comment: text)
        } catch {
            fail(error)
            return
        }
        // The comment is on the text now: no selection, so no Comment button.
        surface.collapseSelection()
        cancelForm(refocusPage: true)
    }

    func cancelForm(refocusPage: Bool = false) {
        guard let form else { return }
        form.removeFromSuperview()
        self.form = nil
        formSelection = nil
        surface.setPending(nil)
        if refocusPage { surface.focusText() }
        layout()
    }

    // MARK: what the buttons do

    private func accept(_ id: String) {
        guard let annotation = store.annotation(id) else { return }
        if annotation.kind == .replace || annotation.kind == .insert, let text = annotation.replacement {
            // The text changes only once the reloaded document arrives; the surface waits for it to flash.
            surface.flashAfterReload(text)
        }
        showToast("Accepted \(annotation.kind.name)")
        Task { @MainActor in
            // Pending edits are saved first, so accepting patches the text as it is on screen.
            await surface.flush()
            accepting.insert(id)
            defer { accepting.remove(id) }
            do { try store.accept(id) } catch { fail(error) }
        }
    }

    private func resolve(_ id: String) {
        guard let annotation = store.annotation(id) else { return }
        do {
            let entry = try store.resolve(id)
            showToast(annotation.isComment ? "Comment dismissed" : "Rejected \(annotation.kind.name)") { [weak self] in
                self?.store.revert(entry)
            }
        } catch {
            fail(error)
        }
    }

    private func saveEdit(_ id: String, _ text: String) -> Bool {
        do { try store.editComment(id, to: text); keepOpen(id); return true } catch { fail(error); return false }
    }

    private func reply(_ id: String, _ text: String) -> Bool {
        do { try store.reply(to: id, body: text); keepOpen(id); return true } catch { fail(error); return false }
    }

    private func showToast(_ message: String, undo: (() -> Void)? = nil) {
        toast.show(message, undo: undo, in: host, centerX: host.textWidth / 2, bottom: 24 + host.contentInsets.top)
    }

    var toastMessage: String? { toast.isHidden ? nil : toast.message }

    // What the self-test looks at and presses.
    /// Cards of annotations that went, still fading out.
    var leavingCount: Int { leaving.count }
    var adderIsHidden: Bool { adder.isHidden }
    var adderFrame: NSRect? { adder.isHidden ? nil : adder.frame }
    func pressCommentButton() { adder.onClick?() }

    private func fail(_ error: Error) {
        guard let window = owner.window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    // MARK: keyboard

    /// ⌃J and ⌃K move between annotations, ⌃↩ accepts the one in focus, ⌃⌫ rejects it, Esc closes
    /// what is open over the text, and in the preview ⌘Z goes to the annotation actions while one
    /// of them is the latest thing the reader did.
    func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if flags == [.control] {
            // In a reply or comment field ⌃↩ posts the text; it is not the accept shortcut.
            if event.keyCode == 36, owner.window?.firstResponder is GrowingTextView { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "j": return navigate(1)
            case "k": return navigate(-1)
            case "\r": return act(on: focusedID) { accept($0) }
            case "\u{7f}": return act(on: focusedID) { resolve($0) }
            default: return false
            }
        }
        // ⌘Z and ⇧⌘Z are ours in the preview and the source text; a reply field keeps its own.
        if event.charactersIgnoringModifiers?.lowercased() == "z" {
            let responder = owner.window?.firstResponder
            if flags == [.command] { return undo(from: responder) }
            if flags == [.command, .shift] { return redo(from: responder) }
        }
        if flags.isEmpty, event.keyCode == 53 {
            if form != nil { cancelForm(refocusPage: true); return true }
            if focusedID != nil { focusedID = nil; refresh(); return true }
        }
        return false
    }

    private func act(on id: String?, _ action: (String) -> Void) -> Bool {
        guard let id, store.annotation(id)?.resolved == false else { return false }
        action(id)
        return true
    }

    /// Focuses the next (or previous) annotation in document order, wrapping round.
    @discardableResult
    func navigate(_ direction: Int) -> Bool {
        let ordered = store.pending.compactMap { annotation in anchors[annotation.id].map { (annotation, $0) } }
            .sorted { $0.1.from < $1.1.from }
        guard !ordered.isEmpty else { return false }
        let current = ordered.firstIndex { $0.0.id == (focusedID ?? lastFocusedID) }
        let next = current.map { (($0 + direction) % ordered.count + ordered.count) % ordered.count }
            ?? (direction > 0 ? 0 : ordered.count - 1)
        return reveal(annotation: ordered[next].0.id)
    }

    /// Focuses an annotation and brings it into view. False when it is not pending or not placed in the text yet.
    @discardableResult
    func reveal(annotation id: String) -> Bool {
        guard store.pending.contains(where: { $0.id == id }), let anchor = anchors[id] else { return false }
        focusedID = id
        refresh()
        surface.select(annotation: id)
        // Its card too, in the pane or open beside the text, when both fit.
        let card = cards[id].flatMap { $0.superview == nil ? nil : (top: $0.frame.minY, bottom: $0.frame.maxY) }
        host.reveal(top: CGFloat(anchor.top), bottom: CGFloat(anchor.bottom), card: card)
        return true
    }

    /// Selects a passage and brings it into view. False when the text no longer has it.
    @discardableResult
    func reveal(passage text: String, before: String) -> Bool {
        guard let spot = surface.select(passage: text, before: before) else { return false }
        host.reveal(top: CGFloat(spot.top), bottom: CGFloat(spot.bottom))
        return true
    }

    /// Says something short about what a click did not do, in the toast.
    func notify(_ message: String) { showToast(message) }

    // MARK: Undo

    // The preview is read-only, so its Undo is the annotation actions' own history; in the source it is
    // one history: the text view's, with the annotation actions in it in order.

    // The one place that decides Undo and Redo, for ⌘Z (`handleKey`) and Edit ▸ Undo (`AppDelegate`),
    // from where the keyboard is: in the source text, the text view's history; in the preview, the
    // annotation actions. Anywhere else (a reply field, the sidebar) it is not ours.
    private enum UndoScope { case source, preview }

    private func undoScope(of responder: NSResponder?) -> UndoScope? {
        guard let view = responder as? NSView else { return nil }
        if sourceOn { return view === source.textView ? .source : nil }
        return view.isDescendant(of: preview) ? .preview : nil
    }

    /// Undoes in the source or the last annotation action. Returns false when Undo belongs to the responder.
    func undo(from responder: NSResponder?) -> Bool {
        switch undoScope(of: responder) {
        case .source:
            guard source.canUndo else { return false }
            source.undo()
            return true
        case .preview: return store.canUndo && store.undo()
        case nil: return false
        }
    }

    func redo(from responder: NSResponder?) -> Bool {
        switch undoScope(of: responder) {
        case .source:
            guard source.canRedo else { return false }
            source.redo()
            return true
        case .preview: return store.canRedo && store.redo()
        case nil: return false
        }
    }

    /// Whether Edit ▸ Undo is available, or nil when the responder decides.
    func canUndo(from responder: NSResponder?) -> Bool? {
        switch undoScope(of: responder) {
        case .source: return source.canUndo
        case .preview: return store.canUndo
        case nil: return nil
        }
    }

    func canRedo(from responder: NSResponder?) -> Bool? {
        switch undoScope(of: responder) {
        case .source: return source.canRedo
        case .preview: return store.canRedo
        case nil: return nil
        }
    }
}
