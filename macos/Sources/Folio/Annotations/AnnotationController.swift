import AppKit
import FolioKit

/// The window's annotation UI: the cards in the comments pane (or, when the pane is closed, the one
/// card that opens next to the text, or every card in the text under its row), the Comment button over a selection, the
/// form for a new comment, the toast, and the keyboard shortcuts. The text itself is shown by a surface (the preview or
/// the source); it draws the highlights and tells this where each annotation is, what is selected and what was clicked.
/// Everything the reader does with an annotation happens here.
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
    private var folds: [String: Fold] = [:]
    private struct Fold {
        let from: CGFloat
        let start: TimeInterval
        let collapsing: Bool
    }
    private static let foldDuration: TimeInterval = 0.2
    /// The file's annotations as they were last seen, to tell what an action or an agent changed
    /// (`CardMotion.changes`).
    private var seen: [Annotation] = []
    /// Annotations being accepted here: their words go from the text before the store hears they are resolved.
    private var accepting: Set<String> = []
    /// What the surface last said, and the annotations whose words just went from it: they keep their last
    /// place for `CardMotion.lostGrace` (the document polls every 0.3 s; an agent writes the text, then the sidecar).
    private var reported: [String: AnchorRect] = [:]
    private var suspects: Set<String> = []
    /// The room for inline cards is being handed to the surface (`setRoom`), which reports where the text
    /// went; and a report then only moved the anchors, so the inline cards are placed again (`placeInline`).
    private var placing = false
    private var placeAgain = false

    // What is moving (see "Coming and going" in docs/architecture/annotation-ui.md), on the window's clock.
    // Each is a start time; what each looks like at a time after it is `CardMotion`'s.
    let clock: FrameClock
    /// New cards: their room opens, then they fade in and settle into place.
    private var arrivals: [String: TimeInterval] = [:]
    /// Cards changing height (a reply came, the reply field opened or closed, a posted comment taking the
    /// form's place): from `from` to their full height, and the cards and text after them with it.
    private var grows: [String: (from: CGFloat, start: TimeInterval)] = [:]
    /// New replies, from the entry `from` on (0 is the annotation): they rise into place and fade in.
    private var newReplies: [String: (from: Int, start: TimeInterval)] = [:]
    /// The cards of annotations that went: an accepted one shows its check first; then they fade, and
    /// their room closes; then they are taken away.
    private var leaving: [String: Leaving] = [:]
    private struct Leaving {
        let view: AnnotationCardView
        /// Where its text was, which it stays beside while it closes up.
        let anchor: AnchorRect?
        let from: CGFloat
        let start: TimeInterval
        let accepted: Bool
    }
    /// Cards moving to another place (an annotation lost its place, an accepted one changed the text): how
    /// far from their new place they were, which they glide across.
    private var glides: [String: (offset: CGFloat, start: TimeInterval)] = [:]
    /// Cards with something new from an agent, since when: their dot shows until the reader points at the
    /// card or its text, or focuses it; then it fades (`seenAt`).
    private var unseen: [String: TimeInterval] = [:]
    private var seenAt: [String: TimeInterval] = [:]
    /// The card open next to the text (pane closed): since when it is showing, and the one that closed, fading.
    private var popIn: (id: String, start: TimeInterval)?
    private var popOut: (view: AnnotationCardView, start: TimeInterval)?
    /// The height of the form whose comment is being posted, while it is.
    private var postedFrom: CGFloat?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// The annotation under the mouse, in the text or as a card.
    private var hoveredID: String?
    private(set) var cards: [String: AnnotationCardView] = [:]
    /// The file as last committed, which both surfaces compare their text with.
    private let committed = CommittedCopy()
    /// Which changes since the last commit are open: the same in both surfaces, so it follows the reader from one to
    /// the other.
    private var review = ChangeReview() {
        didSet {
            guard review != oldValue else { return }
            preview.openChanges = review.open
            source.openChanges = review.open
        }
    }
    /// Where the open changes are in the surface that is showing: each gets a card in the pane, in either mode.
    private var changeAnchors: [ChangeAnchor] = []
    private var changeCards: [Int: ChangeCardView] = [:]
    /// Change cards moving, on the window's clock like the annotations' (`CardMotion`): one that opens comes in,
    /// one that is clicked grows or shrinks, one whose run closed fades and closes up where it was.
    private var changeArrivals: [Int: TimeInterval] = [:]
    private var changeGrows: [Int: (from: CGFloat, start: TimeInterval)] = [:]
    private var changeLeaving: [Int: LeavingChange] = [:]
    private struct LeavingChange {
        let view: ChangeCardView
        let anchor: ChangeAnchor
        let from: CGFloat
        let start: TimeInterval
    }
    /// Where the open runs were last placed: where the card of one that closes stays while it goes.
    private var placedChanges: [Int: ChangeAnchor] = [:]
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

    init(
        owner: EditorWindowController,
        host: EditorScrollView,
        store: AnnotationStore,
        source: SourceEditorView,
        preview: PreviewView
    ) {
        self.owner = owner
        self.host = host
        self.store = store
        self.source = source
        self.preview = preview
        surface = preview
        clock = FrameClock(view: host)
        source.motionClock = clock
        preview.motionClock = clock
        host.floatingHost.addSubview(adder)
        adder.onClick = { [weak self] in self?.startForm() }
        host.onPaneLayout = { [weak self] in self?.layout() }
        host.onScroll = { [weak self] in self?.refreshHover() }
        listen(to: source)
        listen(to: preview)
        committed.onChange = { [weak self] in
            guard let self else { return }
            preview.committedText = committed.text
            source.committedText = committed.text
        }
        source.onHoverChange = { [weak self] id in self?.hoveredChange = id }
        preview.textView.onHoverChange = { [weak self] id in self?.hoveredChange = id }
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
            guard let self, let candidate, candidate === surface else { return }
            let pointed = cards.values.first(where: \.isHovered)?.annotation.id ?? id
            hover(pointed)
            markSeen(pointed)
        }
        candidate.onChanges = { [weak self, weak candidate] list in
            guard let self, let candidate, candidate === surface else { return }
            changeAnchors = list
            layout()
        }
        candidate.onToggleChange = { [weak self] id in self?.review.toggle(id) }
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
            suspects = []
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

    /// Another file is about to be shown (a set's sidebar): it starts with its changes closed. Before the views load it,
    /// which would draw it with the last file's open: they are kept by number (`ChangeReview.open`).
    func closeChanges() {
        review.closeAll()
    }

    /// Another file is on screen (a set's sidebar): nothing of the last one carries over.
    func fileChanged(store newStore: AnnotationStore) {
        store.onChange = nil
        cancelForm()
        stopMotion()
        unseen = [:]
        for card in cards.values { card.removeFromSuperview() }
        cards = [:]
        anchors = [:]
        suspects = []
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
        explain()
    }

    // MARK: from the page

    private func anchorsChanged(_ list: [AnchorRect]) {
        reported = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var latest = reported
        let pending = Set(store.pending.map(\.id))
        let lost =
            anchorsKnown
            ? CardMotion.lostAnchors(
                before: Set(anchors.keys),
                after: Set(latest.keys),
                pending: pending,
                accepting: accepting
            )
            : []
        // An annotation whose words went may only have been accepted (an agent's `folio accept`): the text
        // arrives before the sidecar that says so. It keeps its place for a moment, and is lost only if it
        // is still pending once the sidecar has had time to come.
        if !lost.isEmpty {
            suspects.formUnion(lost)
            DispatchQueue.main.asyncAfter(deadline: .now() + CardMotion.lostGrace) { [weak self] in
                self?.confirmLost(lost)
            }
        }
        let kept = CardMotion.keepingPlace(suspects: suspects, accepting: accepting, pending: pending)
        for id in kept where latest[id] == nil { latest[id] = anchors[id] }
        guard latest != anchors || !anchorsKnown else { return }
        // An accepted suggestion changes the text: the cards in the pane glide to where they go rather than jump.
        let glide = !accepting.isEmpty || leaving.values.contains(where: \.accepted)
        let before = glide ? panePlaces() : [:]
        let moved =
            before.isEmpty
            && CardMotion.onlyMoved(
                before: Set(anchors.keys),
                after: Set(latest.keys),
                lost: lost,
                known: anchorsKnown,
                placing: placing
            )
        anchors = latest
        anchorsKnown = true
        // The room just left for the cards moved the text: the layout that is placing them goes on from where
        // it is now, and the cards themselves have not changed.
        if moved { placeAgain = true } else { refresh() }
        if !before.isEmpty { glideFrom(before) }
    }

    /// The annotations whose words went a moment ago (`anchorsChanged`): those still pending and still not
    /// in the text lost their place. Their cards glide to the end, where they are parked ("Not found in
    /// document"), and the toast says so too, as the card may be out of sight.
    private func confirmLost(_ ids: Set<String>) {
        let lost = CardMotion.confirmedLost(
            ids: ids,
            suspects: suspects,
            pending: Set(store.pending.map(\.id)),
            reported: Set(reported.keys)
        )
        suspects.subtract(ids)
        guard !lost.isEmpty else { return }
        let before = panePlaces()
        // In the text, the card cannot glide past the paragraphs between: a copy of it fades where it was
        // while the room under its row closes, and the card itself comes in where it is parked.
        if inlineShown, !reduced {
            for id in lost {
                guard let card = cards[id], card.superview === host.floatingHost, let anchor = anchors[id] else {
                    continue
                }
                let copy = AnnotationCardView(annotation: card.annotation)
                copy.isInline = true
                copy.isCollapsed = card.isCollapsed
                copy.layoutContent(width: card.frame.width)
                copy.frame = card.frame
                copy.setAccessibilityElement(false)
                host.floatingHost.addSubview(copy)
                let now = startMotion()
                leaving["lost:" + id] = Leaving(
                    view: copy,
                    anchor: anchor,
                    from: card.frame.height,
                    start: now,
                    accepted: false
                )
                arrivals[id] = now
            }
        }
        for id in lost { anchors[id] = nil }
        refresh()
        glideFrom(before)
        for id in lost { cards[id]?.flagLost() }
        showToast(CardMotion.lostMessage(lost.count))
    }

    private func selectionChanged(_ latest: SelectionInfo?) {
        selection = latest
        updateAdder()
    }

    /// The annotation clicked in the text, or nil for a click on plain text.
    private func focus(_ id: String?) {
        if id != nil { focusChange(nil) }
        guard id != focusedID else { return }
        markSeen(id)
        changingFocus { focusedID = id }
    }

    /// The focus moves: the card that had it and the one that gets it change height (the reply field goes
    /// and comes), smoothly, and what is below them follows.
    private func changingFocus(_ change: () -> Void) {
        let ids = [focusedID]
        change()
        let before = (ids + [focusedID]).compactMap { $0 }.compactMap { id in
            cards[id].flatMap { $0.superview == nil || leaving[id] != nil ? nil : (id, $0.frame.height) }
        }
        refresh()
        var grew = false
        for (id, old) in before {
            guard let card = cards[id], card.superview != nil, folds[id] == nil, abs(card.frame.height - old) > 1 else {
                continue
            }
            grows[id] = (old, startMotion())
            grew = true
        }
        if grew { layout() }
    }

    /// The reader pointed at an annotation or focused it: what is new on its card has been seen.
    private func markSeen(_ id: String?) {
        guard let id, unseen.removeValue(forKey: id) != nil else { return }
        seenAt[id] = startMotion()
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
        changingFocus { focusedID = nil }
        surface.focusText()
    }

    /// Reads what is under the mouse now. Scrolling and relayout move cards and text under a still
    /// mouse without telling anyone it left, so the hover is worked out again rather than trusted.
    private func refreshHover() {
        for card in cards.values { card.syncHover() }
        hover(cards.values.first(where: \.isHovered)?.annotation.id ?? surface.annotationUnderMouse())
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
        focusChange(nil)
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
        if !changes.isEmpty { begin(changes) }
        surface.annotationsChanged(store.pending)
        explain()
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
            card.placement = placement(of: annotation.id)
            card.isInline = inlineShown
            let collapse = showsCollapsed(annotation.id)
            if collapse != card.isCollapsed, folds[annotation.id] == nil, card.isInline,
                card.superview === host.floatingHost,
                card.frame.height > 0, !reduced
            {
                folds[annotation.id] = Fold(from: card.frame.height, start: startMotion(), collapsing: collapse)
            }
            card.isCollapsed = collapse && folds[annotation.id]?.collapsing != true
        }
        surface.emphasized = Set([focusedID, hoveredID].compactMap { $0 })
        layout()
    }

    private func placement(of id: String) -> AnnotationPlacement {
        guard let anchor = anchors[id] else { return anchorsKnown ? .missing : .placed }
        return anchor.isAmbiguous ? .ambiguous : .placed
    }

    private func makeCard(_ annotation: Annotation) -> AnnotationCardView {
        let card = AnnotationCardView(annotation: annotation)
        card.handlers = AnnotationCardHandlers(
            focus: { [weak self] id in self?.focus(id) },
            hover: { [weak self] id, inside in
                self?.hover(inside ? id : nil)
                if inside { self?.markSeen(id) }
            },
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
        // Without the pane there are no change cards to close up.
        if !(paneShown || host.paneWidth > 0) {
            for gone in changeLeaving.values { gone.view.removeFromSuperview() }
            changeLeaving = [:]
            changeArrivals = [:]
            changeGrows = [:]
        }
        let changes = syncChangeCards()
        if !inlineShown || host.paneWidth > 0 {
            folds = [:]
            for card in cards.values { card.drawnHeight = nil }
            setRoom([:])
        }
        if paneShown || host.paneWidth > 0 {
            popIn = nil
            popOut = nil
            var items: [AnnotationGutterView.Item] = []
            for annotation in pending {
                guard let card = cards[annotation.id] else { continue }
                card.isFloating = false
                let full = card.layoutContent(width: cardWidth)
                card.drawnHeight = movingHeight(annotation.id, full: full)
                let anchor = anchors[annotation.id]
                // Not found in the document: parked after the text.
                items.append(
                    .init(view: card, anchor: anchor.map { CardLayout.Anchor(top: CGFloat($0.top), order: $0.from) })
                )
            }
            // Cards that went close up where they were, and the cards below move up with them.
            for gone in leaving.values where !gone.view.isFloating {
                gone.view.drawnHeight = leavingHeight(gone)
                items.append(
                    .init(
                        view: gone.view,
                        anchor: gone.anchor.map { CardLayout.Anchor(top: CGFloat($0.top), order: $0.from) }
                    )
                )
            }
            for (anchor, card) in changes {
                let full = card.layoutContent(width: cardWidth)
                card.drawnHeight = movingChangeHeight(anchor.id, full: full)
                items.append(.init(view: card, anchor: CardLayout.Anchor(top: CGFloat(anchor.top), order: anchor.from)))
            }
            // Cards of runs that closed fade and close up where they were; the cards below move up with them.
            for gone in changeLeaving.values {
                gone.view.drawnHeight = gone.from * CGFloat(departure(gone).room)
                items.append(
                    .init(
                        view: gone.view,
                        anchor: CardLayout.Anchor(top: CGFloat(gone.anchor.top), order: gone.anchor.from)
                    )
                )
            }
            if let form, let formSelection, paneShown {
                form.isFloating = false
                form.layoutContent(width: cardWidth)
                items.append(
                    .init(
                        view: form,
                        anchor: CardLayout.Anchor(top: CGFloat(formSelection.top), order: formSelection.from)
                    )
                )
            }
            let extent = host.gutter.stack(items, end: host.contentHeight)
            host.setGutterExtent(extent > 0 ? extent + 48 : 0)
            // Where each is drawn for now: settling in, drifting aside on its way out, gliding to a new place.
            for annotation in pending {
                guard let card = cards[annotation.id] else { continue }
                card.frame.origin.y += arrivalOffset(annotation.id) + glideOffset(annotation.id)
            }
            for gone in leaving.values where !gone.view.isFloating {
                gone.view.frame.origin.x += departure(gone).drift
            }
            for (anchor, card) in changes {
                card.frame.origin.y +=
                    changeArrivals[anchor.id].map { CardMotion.arrival(clock.now - $0, reduced: reduced).offset } ?? 0
            }
            for gone in changeLeaving.values {
                gone.view.frame.origin.x += departure(gone).drift
            }
        } else if inlineShown {
            _ = host.gutter.stack([], end: host.contentHeight)
            placeInline()
        } else {
            host.setGutterExtent(0)
            _ = host.gutter.stack([], end: host.contentHeight)
            for card in cards.values where card.annotation.id != focusedID {
                // The card that was open next to the text fades where it is.
                if card.superview === host.floatingHost, card.isFloating, popOut?.view !== card {
                    popOut?.view.removeFromSuperview()
                    popOut = (card, startMotion())
                } else if popOut?.view !== card {
                    card.removeFromSuperview()
                }
            }
            placeOpenCard()
            placeFloatingForm()
        }
        applyMotion()
        updateAdder()
        refreshHover()
    }

    /// Makes and takes away the cards of the open changes to match what the preview reported (none in the
    /// source); returns each with its card, in the order of the text. They live in the pane only: with it
    /// closed the bars and the words in the text are all there is.
    private func syncChangeCards() -> [(ChangeAnchor, ChangeCardView)] {
        let shown = changeAnchors
        let ids = Set(shown.map(\.id))
        // Only in the pane does a card come or go: elsewhere there is none to see.
        let animated = paneShown && host.paneWidth > 0 && !reduced
        for (id, card) in changeCards where !ids.contains(id) {
            changeCards[id] = nil
            changeArrivals[id] = nil
            changeGrows[id] = nil
            if animated, card.superview != nil, card.frame.height > 0, let anchor = placedChanges[id] {
                card.detach()
                changeLeaving[id] = LeavingChange(
                    view: card,
                    anchor: anchor,
                    from: card.frame.height,
                    start: startMotion()
                )
            } else {
                card.removeFromSuperview()
            }
        }
        for anchor in shown where changeCards[anchor.id] == nil && animated {
            changeLeaving[anchor.id]?.view.removeFromSuperview()
            changeLeaving[anchor.id] = nil
            changeArrivals[anchor.id] = startMotion()
        }
        placedChanges = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) })
        if let focusedChange, !ids.contains(focusedChange) { self.focusedChange = nil }
        return shown.map { anchor in
            let card = changeCards[anchor.id] ?? makeChangeCard(anchor)
            card.update(anchor)
            card.isHovered = anchor.id == hoveredChange
            card.isFocused = anchor.id == focusedChange
            return (anchor, card)
        }
    }

    /// The change whose card was clicked: it shows its actions. One focus at a time, with the annotations'.
    private var focusedChange: Int?

    private func focusChange(_ id: Int?) {
        guard id != focusedChange else { return }
        if id != nil, focusedID != nil { changingFocus { focusedID = nil } }
        // The card that had the focus and the one that gets it change height, smoothly.
        let before = [focusedChange, id].compactMap { $0 }.compactMap { id in
            changeCards[id].flatMap { $0.superview == nil ? nil : (id, $0.frame.height) }
        }
        focusedChange = id
        layout()
        var grew = false
        for (changed, old) in before {
            guard let card = changeCards[changed], card.superview != nil, abs(card.frame.height - old) > 1 else {
                continue
            }
            changeGrows[changed] = (old, startMotion())
            grew = true
        }
        if grew { layout() }
    }

    /// The height a change card is drawn at now while it comes in, grows or shrinks; nil when it is not moving.
    private func movingChangeHeight(_ id: Int, full: CGFloat) -> CGFloat? {
        let now = clock.now
        if let start = changeArrivals[id] {
            return full * CGFloat(CardMotion.arrival(now - start, reduced: reduced).room)
        }
        guard let grow = changeGrows[id] else { return nil }
        return grow.from + (full - grow.from) * CGFloat(CardMotion.growth(now - grow.start, reduced: reduced))
    }

    /// The run under the mouse, as its card or its text: both light up.
    private var hoveredChange: Int? {
        didSet {
            guard hoveredChange != oldValue else { return }
            preview.textView.hoveredChange = hoveredChange
            source.hoverChange(hoveredChange)
            for (id, card) in changeCards { card.isHovered = id == hoveredChange }
        }
    }

    /// What the sidecar says about the changes since the last commit, for both views to find in their text.
    private func explain() {
        let explained = (
            store.annotations.filter { $0.acceptedEdit != nil }, store.annotations.filter { $0.reviewMark != nil }
        )
        preview.explanations = explained
        source.explanations = explained
    }

    /// Reads `file` as committed again if it is another file, or HEAD has moved since it was read: on showing a file,
    /// on a change on disk, and when the window comes forward.
    func refreshCommitted(_ file: URL) {
        committed.refresh(file)
    }

    /// The runs of changes in the surface that is showing.
    private var runs: PreviewChanges { surface.runs }

    /// Whether the file has changes since the last commit, for the menu.
    var hasChanges: Bool { !runs.runs.isEmpty }

    /// Whether every change is open: the menu then offers to hide them.
    var isShowingAllChanges: Bool { review.isShowingAll(runs) }

    /// Opens the run `id` and closes the others, with the caret at its start, in view.
    private func openChange(_ id: Int) {
        review.openOnly(id)
        // Opening moves the text: the run is where it is now.
        if let spot = surface.select(change: id) { host.reveal(top: CGFloat(spot.top), bottom: CGFloat(spot.bottom)) }
    }

    /// Go ▸ Next Change and Previous Change: the next (or previous) run opens and the one left closes, round from the
    /// last to the first.
    func goToChange(forward: Bool) {
        if let run = review.step(runs, caret: surface.caret, forward: forward) { openChange(run.id) }
    }

    /// Go ▸ Toggle Change: the change at the caret opens in place, or closes; the others stay as they are.
    func toggleChangeAtCaret() {
        if let run = changeAtCaret { review.toggle(run.id) }
    }

    /// View ▸ Show All Changes: every change opens in place, or, when they all are open, they shut.
    func toggleAllChanges() { review.toggleAll(runs) }

    /// Keep: the change is marked reviewed in the sidecar, and the next one nothing explains opens. With none left they
    /// all close.
    private func keep(_ id: Int) {
        guard let run = runs.run(id: id), let mark = PreviewChanges.reviewMark(of: run, in: surface.markdown) else {
            return
        }
        do { try store.markReviewed(contextBefore: mark.contextBefore, target: mark.target) } catch {
            fail(error)
            return
        }
        if let next = ChangeReview.nextUnreviewed(runs, after: run.range.location) {
            openChange(next.id)
        } else {
            review.closeAll()
        }
    }

    /// The change at the caret in the view that is showing (or the next one after it), for Go ▸ Keep Change and
    /// Revert Change: they act on it open or not.
    var changeAtCaret: PreviewChanges.Run? {
        ChangeReview.atCaret(surface.caret, in: runs, place: surface.changePlace)
    }

    /// Go ▸ Keep Change: as the card's Keep, for a change nothing explains yet.
    func keepChangeAtCaret() {
        if let run = changeAtCaret, run.state == .unreviewed { keep(run.id) }
    }

    /// Go ▸ Revert Change: as the card's Revert.
    func revertChangeAtCaret() {
        if let run = changeAtCaret { revert(run.id) }
    }

    /// Revert: the change's lines are put back as committed, in the view that is showing, and what takes its place
    /// opens.
    private func revert(_ id: Int) {
        if surface.revertChange(id) { review.openOnly(id) }
    }

    private func makeChangeCard(_ anchor: ChangeAnchor) -> ChangeCardView {
        let card = ChangeCardView(anchor)
        let id = anchor.id
        card.onHover = { [weak self] inside in self?.hoveredChange = inside ? id : nil }
        card.onFocus = { [weak self] in self?.focusChange(id) }
        card.onKeep = { [weak self] in self?.keep(id) }
        card.onUnreview = { [weak self] in
            guard let self, case .reviewed(let mark?)? = changeAnchors.first(where: { $0.id == id })?.state else {
                return
            }
            do { try store.unmarkReviewed(mark) } catch { fail(error) }
        }
        card.onRevert = { [weak self] in self?.revert(id) }
        card.onComment = { [weak self] in
            guard let self, surface.selectWords(ofChange: id) else { return }
            startForm()
        }
        changeCards[id] = card
        return card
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
            } else if let moving = movingHeight(annotation.id, full: full) {
                height = moving
                card.drawnHeight = moving
            }
            let anchor = anchors[annotation.id]
            views.append(card)
            let room =
                arrivals[annotation.id].map { CGFloat(CardMotion.arrival(clock.now - $0, reduced: reduced).room) } ?? 1
            items.append(.init(row: anchor?.row, order: anchor?.from ?? Int.max, height: height, presence: room))
        }
        // Cards that went close up under their row, and the text after it closes with them. The row is
        // looked up again: an accepted suggestion changed the text it is in.
        for gone in leaving.values {
            let height = leavingHeight(gone)
            gone.view.drawnHeight = height
            views.append(gone.view)
            let row = gone.anchor.flatMap { anchor in
                let annotation = gone.view.annotation
                guard gone.accepted,
                    let place = CardMotion.acceptedPlace(
                        annotation.kind,
                        from: anchor.from,
                        replacement: annotation.replacement,
                        in: surface.markdown
                    )
                else { return anchor.row.flatMap { surface.row(again: $0) } }
                return surface.row(of: place)
            }
            items.append(
                .init(
                    row: row,
                    order: gone.anchor?.from ?? Int.max,
                    height: height,
                    presence: CGFloat(departure(gone).room)
                )
            )
        }
        if let form, let formSelection {
            form.isFloating = false
            let height = form.layoutContent(width: column.width)
            views.append(form)
            items.append(
                .init(
                    row: surface.row(at: max(formSelection.from, formSelection.to - 1)),
                    order: formSelection.from,
                    height: height
                )
            )
        }
        let laid = CardLayout.inline(items, end: host.contentHeight)
        for (index, top) in laid.placed {
            let view = views[index]
            if view.superview !== host.floatingHost { host.floatingHost.addSubview(view) }
            view.frame.origin = NSPoint(x: column.left, y: top)
        }
        host.setGutterExtent(laid.extent > 0 ? laid.extent + 48 : 0)
        // Last: the surface reports where the text went, and the cards are placed again from there.
        placeAgain = false
        setRoom(laid.room)
        if placeAgain { placeInline() }
    }

    /// Leaves room in the text for the inline cards, keeping the line at the top of the window where
    /// it is: room that comes or goes above it (a card opening, the pane opening) does not move what
    /// is being read.
    private func setRoom(_ room: [Int: CGFloat]) {
        let mark = surface.lineMark(at: host.visibleDocumentRect.minY)
        let wasPlacing = placing
        placing = true
        let changed = surface.setInlineRoom(room)
        placing = wasPlacing
        guard changed, let mark, let top = surface.lineTop(of: mark.index) else { return }
        host.scroll(by: top - mark.top)
    }

    /// The height a card opening or folding is drawn at now, eased like the pane's slide.
    private func foldedHeight(_ fold: Fold, full: CGFloat) -> CGFloat {
        let to = fold.collapsing ? AnnotationCardView.collapsedHeight : full
        let eased = CardMotion.easeInOut(CardMotion.progress(clock.now - fold.start, duration: Self.foldDuration))
        return fold.from + (to - fold.from) * CGFloat(eased)
    }

    // MARK: coming and going

    /// Annotations came, went or got replies: their cards and marks start moving. The cards that went are
    /// taken out of `cards` now, while it is known where they were, and kept until they have gone.
    private func begin(_ changes: CardMotion.Changes) {
        let now = startMotion()
        // An accepted suggestion's words change: the text flashes what it put in instead (`flashAfterReload`).
        surface.animateMarks(
            arriving: changes.added,
            leaving: Set(changes.removed.filter { $0.value != .accepted }.keys)
        )
        for (id, outcome) in changes.removed {
            guard let card = cards[id] else { continue }
            cards[id] = nil
            arrivals[id] = nil
            grows[id] = nil
            newReplies[id] = nil
            guard card.superview != nil, card.frame.height > 0 else {
                card.removeFromSuperview()
                continue
            }
            card.handlers = AnnotationCardHandlers()
            card.isLinked = false
            card.setAccessibilityElement(false)
            leaving[id] = Leaving(
                view: card,
                anchor: anchors[id],
                from: card.frame.height,
                start: now,
                accepted: outcome == .accepted
            )
        }
        for id in changes.added {
            // A comment posted from the form takes the form's place: it starts at the form's height, already there.
            if let postedFrom { grows[id] = (postedFrom, now) } else { arrivals[id] = now }
        }
        for (id, count) in changes.replied {
            guard let card = cards[id], card.superview != nil else { continue }
            grows[id] = (card.frame.height, now)
            newReplies[id] = (count, now)
        }
        for id in CardMotion.unseen(changes, in: store.annotations) {
            unseen[id] = now
            seenAt[id] = nil
        }
    }

    /// Starts the clock for what is moving here; returns the time it starts at.
    @discardableResult
    private func startMotion() -> TimeInterval {
        clock.run(self) { [weak self] in self?.motionStep() ?? false }
    }

    /// A frame of the cards moving: what has finished is let go, and everything is laid out again.
    /// Returns whether anything still moves.
    private func motionStep() -> Bool {
        let now = clock.now
        arrivals = arrivals.filter { now - $0.value < CardMotion.arrivalLength(reduced: reduced) }
        grows = grows.filter { now - $0.value.start < CardMotion.open }
        for (id, reply) in newReplies where now - reply.start >= CardMotion.replyLength(reduced: reduced) {
            newReplies[id] = nil
            cards[id]?.moveEntries(from: reply.from, alpha: 1, rise: 0)
        }
        for (id, gone) in leaving
        where now - gone.start >= CardMotion.departureLength(accepted: gone.accepted, reduced: reduced) {
            gone.view.removeFromSuperview()
            leaving[id] = nil
        }
        changeArrivals = changeArrivals.filter { now - $0.value < CardMotion.arrivalLength(reduced: reduced) }
        changeGrows = changeGrows.filter { now - $0.value.start < CardMotion.open }
        for (id, gone) in changeLeaving
        where now - gone.start >= CardMotion.departureLength(accepted: false, reduced: reduced) {
            gone.view.removeFromSuperview()
            changeLeaving[id] = nil
        }
        glides = glides.filter { now - $0.value.start < CardMotion.glide }
        seenAt = seenAt.filter { now - $0.value < CardMotion.pop }
        if let pop = popIn, now - pop.start >= CardMotion.pop { popIn = nil }
        if let pop = popOut, now - pop.start >= CardMotion.pop {
            pop.view.removeFromSuperview()
            popOut = nil
        }
        let folded = folds.filter { now - $0.value.start >= Self.foldDuration }.map(\.key)
        for id in folded {
            folds[id] = nil
            // A folded card shows its collapsed view now; `refresh` would otherwise see a card that is not
            // collapsed yet and start folding it again, for ever.
            cards[id]?.isCollapsed = showsCollapsed(id)
        }
        let dotsArriving = unseen.values.contains { now - $0 < CardMotion.fadeInDelay + CardMotion.pop }
        let moving =
            !(arrivals.isEmpty && grows.isEmpty && newReplies.isEmpty && leaving.isEmpty && glides.isEmpty
            && seenAt.isEmpty && folds.isEmpty && popIn == nil && popOut == nil
            && changeArrivals.isEmpty && changeGrows.isEmpty && changeLeaving.isEmpty) || dotsArriving
        if folded.isEmpty { layout() } else { refresh() }
        return moving
    }

    /// The height a card is drawn at now while it comes in, grows or shrinks; nil when it is not moving.
    private func movingHeight(_ id: String, full: CGFloat) -> CGFloat? {
        let now = clock.now
        if let start = arrivals[id] { return full * CGFloat(CardMotion.arrival(now - start, reduced: reduced).room) }
        guard let grow = grows[id] else { return nil }
        return grow.from + (full - grow.from) * CGFloat(CardMotion.growth(now - grow.start, reduced: reduced))
    }

    private func departure(_ gone: Leaving) -> CardMotion.Departure {
        CardMotion.departure(clock.now - gone.start, accepted: gone.accepted, reduced: reduced)
    }

    private func departure(_ gone: LeavingChange) -> CardMotion.Departure {
        CardMotion.departure(clock.now - gone.start, accepted: false, reduced: reduced)
    }

    /// The height a card that went is drawn at now, closing up.
    private func leavingHeight(_ gone: Leaving) -> CGFloat {
        gone.from * CGFloat(departure(gone).room)
    }

    /// How far above its place a new card is drawn now, settling into it (in the pane).
    private func arrivalOffset(_ id: String) -> CGFloat {
        arrivals[id].map { CardMotion.arrival(clock.now - $0, reduced: reduced).offset } ?? 0
    }

    /// How far from its place a card moving to it is drawn now.
    private func glideOffset(_ id: String) -> CGFloat {
        glides[id].map { $0.offset * CGFloat(CardMotion.gliding(clock.now - $0.start, reduced: reduced)) } ?? 0
    }

    /// Where the cards in the pane are drawn now, to glide from when they are placed again.
    private func panePlaces() -> [String: CGFloat] {
        guard paneShown, host.paneWidth >= AnnotationStyle.paneWidth else { return [:] }
        var places: [String: CGFloat] = [:]
        for (id, card) in cards where card.superview === host.gutter { places[id] = card.frame.minY }
        return places
    }

    /// The cards were placed again: those that moved glide from where they were drawn (`before`).
    private func glideFrom(_ before: [String: CGFloat]) {
        guard !reduced else { return }
        var moved = false
        for (id, was) in before {
            guard let card = cards[id], card.superview === host.gutter else { continue }
            let offset = was - (card.frame.minY - glideOffset(id))
            guard abs(offset) > 1 else { continue }
            glides[id] = (offset, startMotion())
            moved = true
        }
        if moved { layout() }
    }

    /// What every card looks like now: how faded in or out, its check, its new replies, its dot.
    private func applyMotion() {
        let now = clock.now
        for (id, card) in cards where popOut?.view !== card {
            var alpha = arrivals[id].map { CGFloat(CardMotion.arrival(now - $0, reduced: reduced).alpha) } ?? 1
            if let pop = popIn, pop.id == id {
                alpha = CGFloat(CardMotion.easeOut(CardMotion.progress(now - pop.start, duration: CardMotion.pop)))
            }
            card.motionAlpha = alpha
            if let reply = newReplies[id] {
                let shown = CardMotion.reply(now - reply.start, reduced: reduced)
                card.moveEntries(from: reply.from, alpha: CGFloat(shown.alpha), rise: shown.rise)
            }
            if let since = unseen[id] {
                card.dotLevel = CGFloat(
                    CardMotion.easeOut(
                        CardMotion.progress(now - since, delay: CardMotion.fadeInDelay, duration: CardMotion.pop)
                    )
                )
            } else if let since = seenAt[id] {
                card.dotLevel = CGFloat(
                    1 - CardMotion.easeIn(CardMotion.progress(now - since, duration: CardMotion.pop))
                )
            } else {
                card.dotLevel = 0
            }
        }
        for gone in leaving.values {
            let state = departure(gone)
            gone.view.motionAlpha = CGFloat(state.alpha)
            gone.view.acceptance = gone.accepted ? CGFloat(state.check) : nil
        }
        if let pop = popOut {
            pop.view.motionAlpha = CGFloat(
                1 - CardMotion.easeIn(CardMotion.progress(now - pop.start, duration: CardMotion.pop))
            )
        }
        for (id, card) in changeCards {
            card.motionAlpha =
                changeArrivals[id].map { CGFloat(CardMotion.arrival(now - $0, reduced: reduced).alpha) } ?? 1
        }
        for gone in changeLeaving.values {
            gone.view.motionAlpha = CGFloat(departure(gone).alpha)
        }
    }

    /// Another file or mode: what was moving is put where it ends.
    private func stopMotion() {
        clock.stop(self)
        for gone in changeLeaving.values { gone.view.removeFromSuperview() }
        changeLeaving = [:]
        changeArrivals = [:]
        changeGrows = [:]
        for card in changeCards.values {
            card.motionAlpha = 1
            card.drawnHeight = nil
        }
        for gone in leaving.values { gone.view.removeFromSuperview() }
        popOut?.view.removeFromSuperview()
        leaving = [:]
        arrivals = [:]
        grows = [:]
        newReplies = [:]
        glides = [:]
        seenAt = [:]
        folds = [:]
        popIn = nil
        popOut = nil
        for card in cards.values {
            card.motionAlpha = 1
            card.moveEntries(from: 0, alpha: 1, rise: 0)
        }
    }

    /// The card of the annotation clicked in the text, next to it; flips above near the bottom.
    private func placeOpenCard() {
        guard let id = focusedID, let card = cards[id], let anchor = anchors[id] else { return }
        card.isFloating = true
        let height = card.layoutContent(width: cardWidth)
        // It fades in as it opens, or back in when it was closing.
        if card.superview !== host.floatingHost || popOut?.view === card {
            if popOut?.view === card { popOut = nil }
            host.floatingHost.addSubview(card)
            popIn = (id, startMotion())
        }
        card.frame.origin = CardLayout.floatingOrigin(
            size: CGSize(width: cardWidth, height: height),
            left: CGFloat(anchor.left),
            top: CGFloat(anchor.top),
            bottom: CGFloat(anchor.bottom),
            visible: host.visibleDocumentRect,
            textWidth: host.textWidth
        )
        // It settles a few points away from the text into place: below the text it comes down, above it up.
        if let pop = popIn, pop.id == id, !reduced {
            let rest =
                1 - CGFloat(CardMotion.easeOut(CardMotion.progress(clock.now - pop.start, duration: CardMotion.pop)))
            card.frame.origin.y += (card.frame.minY >= CGFloat(anchor.top) ? -1 : 1) * CardMotion.popDrift * rest
        }
    }

    private func placeFloatingForm() {
        guard let form, let formSelection else { return }
        form.isFloating = true
        let height = form.layoutContent(width: cardWidth)
        if form.superview !== host.floatingHost { host.floatingHost.addSubview(form) }
        form.frame.origin = CardLayout.floatingOrigin(
            size: CGSize(width: cardWidth, height: height),
            left: CGFloat(formSelection.left),
            top: CGFloat(formSelection.top),
            bottom: CGFloat(formSelection.endBottom),
            visible: host.visibleDocumentRect,
            textWidth: host.textWidth
        )
    }

    // MARK: the Comment button and the form

    private func updateAdder() {
        guard let selection, form == nil, surface.hasKeyboardFocus || adder.isHidden == false else {
            adder.isHidden = true
            return
        }
        // Above the first line, centred; below it when there is no room above, near the top of the window.
        adder.frame.origin = CardLayout.adderOrigin(
            size: adder.frame.size,
            left: CGFloat(selection.left),
            right: CGFloat(selection.right),
            top: CGFloat(selection.top),
            bottom: CGFloat(selection.bottom),
            visible: host.visibleDocumentRect,
            textWidth: host.textWidth
        )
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
        // Pending edits are saved first, so accepting patches the text as it is on screen.
        guard surface.flush() else { return }
        accepting.insert(id)
        defer { accepting.remove(id) }
        // The text changes only once the reloaded document arrives; the surface waits for it to flash.
        let putsIn = annotation.kind == .replace || annotation.kind == .insert
        surface.flashAfterReload(putsIn ? annotation.replacement : nil)
        do {
            try store.accept(id)
            showToast("Accepted \(annotation.kind.name)")
        } catch {
            surface.flashAfterReload(nil)
            // The text may have been written and the sidecar not: then its words are gone, and it is lost as any other.
            accepting.remove(id)
            anchorsChanged(Array(reported.values))
            fail(error)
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
        do {
            try store.editComment(id, to: text)
            keepOpen(id)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    private func reply(_ id: String, _ text: String) -> Bool {
        do {
            try store.reply(to: id, body: text)
            keepOpen(id)
            return true
        } catch {
            fail(error)
            return false
        }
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
            if form != nil {
                cancelForm(refocusPage: true)
                return true
            }
            if focusedID != nil {
                changingFocus { focusedID = nil }
                return true
            }
            // Last, Esc shuts the changes that are open in place.
            if !review.open.isEmpty {
                review.closeAll()
                return true
            }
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
        let next =
            current.map { (($0 + direction) % ordered.count + ordered.count) % ordered.count }
            ?? (direction > 0 ? 0 : ordered.count - 1)
        return reveal(annotation: ordered[next].0.id)
    }

    /// Focuses an annotation and brings it into view. False when it is not pending or not placed in the text yet.
    @discardableResult
    func reveal(annotation id: String) -> Bool {
        guard store.pending.contains(where: { $0.id == id }), anchors[id] != nil else { return false }
        markSeen(id)
        changingFocus { focusedID = id }
        surface.select(annotation: id)
        // Where it is now: selecting can fold or unfold a picture, which moves the text.
        guard let anchor = anchors[id] else { return false }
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

    /// Whether Edit ▸ Undo is available: where it is not ours, the responder's undo manager knows.
    func canUndo(from responder: NSResponder?) -> Bool {
        switch undoScope(of: responder) {
        case .source: return source.canUndo
        case .preview: return store.canUndo
        case nil: return responder?.undoManager?.canUndo ?? false
        }
    }

    func canRedo(from responder: NSResponder?) -> Bool {
        switch undoScope(of: responder) {
        case .source: return source.canRedo
        case .preview: return store.canRedo
        case nil: return responder?.undoManager?.canRedo ?? false
        }
    }
}
