import AppKit
import FolioKit

/// A window around the preview and the source, with the native toolbar for its two toggles. This is
/// the shared part; `FolioWindowController` shows one file, `SetWindowController` a set.
class EditorWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    /// Holds the preview and the source, each as tall as its text; this is what scrolls.
    let scrollHost: EditorScrollView
    let workspace: Workspace

    /// Where each file of the window was scrolled to when it was left (see `EditorScrollView.scrollFraction`).
    private var scrollFractions: [String: CGFloat] = [:]

    /// What the window shows of the document, and whether the comments pane is open. Both are the
    /// app's own state: the toolbar and the View menu change them, and the page is not asked.
    private(set) var mode: EditorMode = .preview
    private(set) var commentsOn = false
    var sourceOn: Bool { mode == .source }
    /// Whether the cards are in the text when the pane is closed: the app's choice, for every window.
    var commentsInline: Bool { AppConfig.commentsInline }
    private var switchingMode = false
    /// Unresolved annotations in the file on screen; the badge on the comments icon.
    var pendingCount: Int { currentStore.pending.count }

    private static let sourceID = NSToolbarItem.Identifier("source")
    private static let commentsID = NSToolbarItem.Identifier("comments")
    private static let findID = NSToolbarItem.Identifier("find")

    // Plain toolbar items, so the system sizes and draws them like any other app's.
    // A toggle shows as on with the filled form of its symbol.
    private let sourceItem = NSToolbarItem(itemIdentifier: EditorWindowController.sourceID)
    private let commentsItem = NSToolbarItem(itemIdentifier: EditorWindowController.commentsID)
    let findItem = NSSearchToolbarItem(itemIdentifier: EditorWindowController.findID)
    /// The search field collapses to its icon by squeezing it to this width, and expands to the item's preferred one.
    private let findWidth: NSLayoutConstraint
    private static let collapsedFindWidth: CGFloat = 36

    /// The only file of a single-file window (the first of a set).
    var files: Document { workspace.entries[0].document }

    /// The file on screen: the only one, or the one chosen in a set's sidebar.
    var currentDocument: Document { files }

    private var stores: [String: AnnotationStore] = [:]

    /// The annotations of `document`; one store per file, so a set keeps each file's history.
    func store(for document: Document) -> AnnotationStore {
        if let store = stores[document.id] { return store }
        let store = AnnotationStore(document: document)
        stores[document.id] = store
        return store
    }

    /// The annotations of the file on screen.
    var currentStore: AnnotationStore { store(for: currentDocument) }

    /// The annotation UI of this window: the comments pane, the open card, the comment form.
    private(set) var annotations: AnnotationController!

    /// Toolbar items before the toggles, which sit at the trailing edge.
    var leadingToolbarItems: [NSToolbarItem.Identifier] { [] }
    /// Toolbar items after Find, at the trailing edge: a set window's Open pane, past its tracking separator.
    var trailingToolbarItems: [NSToolbarItem.Identifier] { [] }

    /// `fullHeightSidebar`: the window gets a sidebar that runs to its top edge; the subclass
    /// installs the toolbar once it has built the split view the toolbar has to follow.
    init(workspace: Workspace, fullHeightSidebar: Bool = false) {
        self.workspace = workspace
        scrollHost = EditorScrollView(source: SourceEditorView(frame: .zero), preview: PreviewView(frame: .zero))
        // Whatever focuses the field (a click on it, Find, Tab) unfolds it.
        let field = FindField()
        findItem.searchField = field
        findWidth = findItem.searchField.widthAnchor.constraint(equalToConstant: Self.collapsedFindWidth)
        findWidth.isActive = true

        // The text's own background, so resizing never flashes white.
        let background = AppConfig.color(\.background)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        if !fullHeightSidebar { window.contentView = scrollHost }
        window.backgroundColor = background
        window.minSize = NSSize(width: 480, height: 320)
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none

        super.init(window: window)
        shouldCascadeWindows = true

        if let field = findItem.searchField as? FindField {
            field.isFolded = { [weak self] in !(self?.findExpanded ?? true) }
            field.unfold = { [weak self] done in self?.setFindExpanded(true, completion: done) }
        }
        findItem.searchField.delegate = self
        findItem.resignsFirstResponderWithCancel = false
        findItem.searchField.target = self
        findItem.searchField.action = #selector(findNext(_:))

        if !fullHeightSidebar { installToolbar() }

        for (item, label, action) in [
            (sourceItem, "Preview", #selector(toggleSource(_:))),
            (commentsItem, "Comments", #selector(toggleComments(_:))),
        ] {
            item.label = label
            item.toolTip = label
            item.target = self
            item.action = action
            item.isBordered = true
        }
        syncButtons()
        scrollHost.preview.linkState = { [weak self] url in self?.linkState(url) ?? .live }
        scrollHost.preview.onLink = { [weak self] url in self?.follow(url) }
        scrollHost.preview.onFileLink = { [weak self] url in self?.follow(file: url) }
        scrollHost.preview.load(currentDocument)
        annotations = AnnotationController(owner: self, host: scrollHost, store: currentStore,
                                           source: scrollHost.source, preview: scrollHost.preview)
        annotations.onPendingChange = { [weak self] in
            self?.syncButtons()
            // Resolved or put back here (our own writes are not reported by the poller): links to it follow.
            AppServer.refreshLinks()
        }
        let keys: (NSEvent) -> Bool = { [weak self] event in self?.annotations.handleKey(event) ?? false }
        scrollHost.source.textView.keyHandler = keys
        scrollHost.source.textView.onLink = { [weak self] url in self?.follow(source: url) }
        scrollHost.preview.textView.keyHandler = keys
        syncButtons()

        workspace.onEvent = { [weak self] type, id in self?.workspaceEvent(type, id) }
        workspace.startWatching()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: links into Folio

    /// How a link in the preview stands: a link to an annotation or a passage by what the windows have open,
    /// a wiki link by the window's wiki, which a set window with a folder has (`SetWindowController`).
    func linkState(_ url: URL) -> PreviewBuilder.LinkState {
        if url.host == "wiki" { return .dead("This window has no wiki folder") }
        guard let link = FolioLink(url) else { return .live }
        return AppServer.deadReason(of: link).map { .dead($0) } ?? .live
    }

    /// The wiki pages that link to an annotation of the file on screen; a set window with a wiki folder has some.
    func references(for annotation: String) -> [Backlink] { [] }

    /// A click on one of them in a card.
    func openReference(_ backlink: Backlink) {}

    /// The open items (`- [ ] … #waiting`) that link to an annotation of the file on screen.
    func openItems(for annotation: String) -> [OpenEntry] { [] }

    /// The tags that make a task item open: a set lists its own.
    var openTags: [OpenTag] { OpenTag.defaults }

    /// A box ticked on a card.
    func tickOpenItem(_ entry: OpenEntry) {}

    /// A click on a link to another file: a markdown file opens (in the set window that has it), anything
    /// else in the app the system picks.
    func follow(file link: URL) {
        guard let url = WikiLinks.file(for: link, relativeTo: currentDocument.file) else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return AppServer.tell("That file isn't here") }
        if WelcomeDropView.isMarkdown(url) { _ = AppServer.reveal(url, annotation: nil) } else { NSWorkspace.shared.open(url) }
    }

    /// A click on a live link in the preview.
    func follow(_ url: URL) {
        guard url.host != "wiki", let link = FolioLink(url) else { return }
        AppServer.open(link)
    }

    /// A ⌘-click on a link in the source, followed as a click on it in the preview would be. A dead link
    /// into Folio says why, as the preview does when the mouse rests on it.
    func follow(source url: URL) {
        if url.scheme == nil || url.isFileURL { return follow(file: url) }
        guard url.scheme == "folio" else { NSWorkspace.shared.open(url); return }
        if case .dead(let reason) = linkState(url) { return AppServer.tell(reason) }
        follow(url)
    }

    func installToolbar() {
        let toolbar = NSToolbar(identifier: "FolioToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window?.toolbar = toolbar
        // The icon the field folds into opens it like Find does.
        DispatchQueue.main.async { [self] in
            let icon = findItem.searchField.superview?.subviews.compactMap { $0 as? NSButton }.first
            icon?.target = self
            icon?.action = #selector(showFind(_:))
        }
    }

    /// Remember where `id` is scrolled to before another file replaces it.
    func rememberScroll(of id: String) {
        scrollFractions[id] = scrollHost.scrollFraction
    }

    /// Scroll to where `id` was left, or its top for a file not seen before.
    func restoreScroll(of id: String) {
        scrollHost.scroll(toFraction: scrollFractions[id] ?? 0)
    }

    /// A file changed: the text and the annotations follow. Subclasses also update what they show.
    func workspaceEvent(_ type: String, _ id: String) {
        if type == "folio:changed", let document = workspace.document(id: id) { store(for: document).reload() }
        // The source follows the file it is showing, unless typing is waiting to be saved.
        if type == "md:changed", mode == .source, workspace.document(id: id) === currentDocument {
            scrollHost.source.reloadFromDisk()
            // A checkout changes the file and moves HEAD: the change marks compare with the new commit.
            scrollHost.source.refreshCommitted()
        }
        if type == "md:changed", workspace.document(id: id) === currentDocument { scrollHost.preview.reloadFromDisk() }
        // An annotation or a passage a link points at may have gone, or come back.
        if type == "md:changed" || type == "folio:changed" { AppServer.refreshLinks() }
    }

    func stopWatching() {
        workspace.stopWatching()
    }

    // MARK: toggles

    @objc func toggleSource(_ sender: Any?) {
        setMode(mode == .preview ? .source : .preview)
    }

    @objc func toggleComments(_ sender: Any?) {
        commentsOn.toggle()
        annotations.refreshMode()
        syncButtons()
    }

    /// View ▸ Comments Inline: the cards go into the text, or float again, in every window whose pane is closed.
    @objc func toggleCommentsInline(_ sender: Any?) {
        Self.setCommentsInline(!AppConfig.commentsInline)
    }

    /// Keeps the choice of View ▸ Comments Inline and Settings ▸ General, and lays out every window again.
    static func setCommentsInline(_ on: Bool) {
        AppConfig.commentsInline = on
        for window in NSApp.windows {
            (window.windowController as? EditorWindowController)?.annotations.refreshMode()
        }
    }

    // MARK: change marks

    /// Go ▸ Next Change and Previous Change: the source's caret goes to the next run of lines changed since
    /// the last commit (`SourceEditorView.goToChange`).
    @objc func nextChange(_ sender: Any?) { scrollHost.source.goToChange(forward: true) }
    @objc func previousChange(_ sender: Any?) { scrollHost.source.goToChange(forward: false) }

    // MARK: text zoom

    /// View ▸ Bigger Text, Smaller Text and Actual Size: the text of every window, one step (`TextZoom.levels`).
    @objc func biggerText(_ sender: Any?) {
        if let scale = TextZoom.bigger(AppConfig.textZoom) { Self.setTextZoom(scale) }
    }
    @objc func smallerText(_ sender: Any?) {
        if let scale = TextZoom.smaller(AppConfig.textZoom) { Self.setTextZoom(scale) }
    }
    @objc func actualSizeText(_ sender: Any?) { Self.setTextZoom(1) }

    /// What a pinch has gathered towards the next step (`TextZoom.pinch`).
    private var pinchGathered: CGFloat = 0

    /// A pinch on the trackpad steps the text bigger or smaller, as the keys do.
    override func magnify(with event: NSEvent) {
        if event.phase == .began { pinchGathered = 0 }
        let (scale, left) = TextZoom.pinch(AppConfig.textZoom, gathered: pinchGathered + event.magnification)
        pinchGathered = event.phase == .ended || event.phase == .cancelled ? 0 : left
        Self.setTextZoom(scale)
    }

    /// Keeps the text's zoom and lays out every window again at it, each staying about as far into its document.
    static func setTextZoom(_ scale: CGFloat) {
        guard TextZoom.level(scale) != AppConfig.textZoom else { return }
        AppConfig.textZoom = scale
        for window in NSApp.windows {
            guard let editor = window.windowController as? EditorWindowController else { continue }
            let fraction = editor.scrollHost.scrollFraction
            editor.scrollHost.preview.zoomChanged()
            editor.scrollHost.source.zoomChanged()
            editor.scrollHost.scroll(toFraction: fraction)
        }
    }

    @objc func collapseComment(_ sender: Any?) { annotations.collapseFocused() }
    @objc func expandComment(_ sender: Any?) { annotations.expandFocused() }
    @objc func collapseAllComments(_ sender: Any?) { annotations.setAllCollapsed(true) }
    @objc func expandAllComments(_ sender: Any?) { annotations.setAllCollapsed(false) }

    /// The source and comments items say what choosing them does (`MenuTitles`).
    /// Comments Inline is about the pane being closed: dimmed while it is open, its tick the app's choice.
    /// Collapse and expand are about the inline cards, so they are dimmed when none are shown.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSource(_:)):
            item.title = MenuTitles.mode(sourceOn: sourceOn)
            return true
        case #selector(toggleComments(_:)):
            item.title = MenuTitles.pane("Comments", shown: commentsOn)
            return true
        case #selector(toggleCommentsInline(_:)):
            item.state = commentsInline ? .on : .off
            return !commentsOn
        case #selector(nextChange(_:)), #selector(previousChange(_:)):
            return mode == .source && !scrollHost.source.changes.changes.isEmpty
        case #selector(biggerText(_:)):
            return TextZoom.bigger(AppConfig.textZoom) != nil
        case #selector(smallerText(_:)):
            return TextZoom.smaller(AppConfig.textZoom) != nil
        case #selector(actualSizeText(_:)):
            return AppConfig.textZoom != 1
        case #selector(collapseComment(_:)), #selector(expandComment(_:)):
            return annotations.canFoldFocused
        case #selector(collapseAllComments(_:)), #selector(expandAllComments(_:)):
            return annotations.inlineShown
        default:
            return true
        }
    }

    /// Shows the preview or the source. What was typed in the one is saved first, and the other
    /// picks up the file; the reader stays about as far into the document.
    func setMode(_ new: EditorMode) {
        guard new != mode, !switchingMode else { return }
        switchingMode = true
        let fraction = scrollHost.scrollFraction
        Task { @MainActor in
            defer { switchingMode = false }
            switch new {
            case .source:
                scrollHost.source.load(currentDocument)
            case .preview:
                // The preview shows the file: unsaved typing would be lost on the way back.
                guard scrollHost.source.flushSave() else { return }
                scrollHost.preview.reloadFromDisk()
            }
            // Annotation actions are kept in the preview's history or the text view's; Undo in
            // one mode must not reach past what was done in the other.
            for store in stores.values { store.forgetHistory() }
            mode = new
            scrollHost.mode = new
            scrollHost.scroll(toFraction: fraction)
            annotations.refreshMode()
            syncButtons()
            window?.makeFirstResponder(textResponder)
        }
    }

    // MARK: find

    // The toolbar's search field drives `find` of the preview or the source (`PreviewView.find`,
    // `SourceEditorView.find`), which select the match.

    @objc func showFind(_ sender: Any?) {
        // A folded field unfolds first and takes the keyboard by itself (`FindField`).
        window?.makeFirstResponder(findItem.searchField)
        // Not `selectText`: it ends the editing session the field has just begun, which folds it again.
        if findExpanded { findItem.searchField.currentEditor()?.selectAll(nil) }
    }

    /// Whether the search field is out, not folded into its icon.
    var findExpanded: Bool { findWidth.constant > Self.collapsedFindWidth }

    /// Slides the field out or folds it into the icon. `completion` runs once it has its width.
    func setFindExpanded(_ on: Bool, completion: (() -> Void)? = nil) {
        let width = on ? findItem.preferredWidthForSearchField : Self.collapsedFindWidth
        guard findWidth.constant != width else { completion?(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.allowsImplicitAnimation = true
            findWidth.animator().constant = width
        } completionHandler: { completion?() }
    }

    /// A field with nothing in it folds back into the icon once it is left; one with text stays, so Find Next keeps working.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSSearchField === findItem.searchField else { return }
        let typed = (notification.userInfo?["NSFieldEditor"] as? NSText)?.string ?? findItem.searchField.stringValue
        guard typed.isEmpty, findItem.searchField.stringValue.isEmpty else { return }
        setFindExpanded(false)
    }

    @objc func findNext(_ sender: Any?) { find(backwards: false) }

    @objc func findPrevious(_ sender: Any?) { find(backwards: true) }

    private func find(backwards: Bool) {
        let text = findItem.searchField.stringValue
        guard !text.isEmpty else { return }
        if mode == .source {
            scrollHost.source.find(text, backwards: backwards)
        } else {
            scrollHost.preview.find(text, backwards: backwards)
        }
    }

    // Clearing the field (its clear button, or deleting the text) ends the search but not the editing:
    // the cursor stays in the field. Esc leaves it for the text.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === findItem.searchField, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        window?.makeFirstResponder(textResponder)
        return true
    }

    /// What has the keyboard when the text does: the source or the preview.
    private var textResponder: NSView {
        mode == .source ? scrollHost.source.textView : scrollHost.preview.textView
    }

    private func syncButtons() {
        // The toolbar draws every symbol at its own fixed size (point size, scale and
        // image size are ignored), so the visual weight is chosen by the symbol.
        // The document is "selected" while its rendered preview shows; clicking it switches to the source.
        sourceItem.image = NSImage(systemSymbolName: sourceOn ? "doc.text" : "doc.text.fill",
                                   accessibilityDescription: "Preview")
        sourceItem.toolTip = sourceOn ? "Show the preview" : "Show the markdown source"
        commentsItem.image = commentsImage()
        commentsItem.toolTip = pendingCount == 0 ? "Comments" : "Comments (\(pendingCount))"
    }

    /// The comments bubble; with pending annotations, a plain bubble with their number inside
    /// (cut out of the filled one), so the count is a quiet detail of the icon itself.
    private func commentsImage() -> NSImage? {
        guard pendingCount > 0 else {
            return NSImage(systemSymbolName: commentsOn ? "text.bubble.fill" : "text.bubble",
                           accessibilityDescription: "Comments")
        }
        // The toolbar scales its own symbols up but draws this image as is, so it starts larger
        // to match the other icons.
        guard let bubble = NSImage(systemSymbolName: commentsOn ? "bubble.fill" : "bubble",
                                   accessibilityDescription: "Comments")?
            .withSymbolConfiguration(.init(pointSize: 17.5, weight: .regular)) else { return nil }
        let text = pendingCount > 99 ? "99+" : String(pendingCount)
        let size = bubble.size
        let image = NSImage(size: size, flipped: false) { rect in
            bubble.draw(in: rect)
            let font = NSFont.systemFont(ofSize: rect.height * (text.count > 1 ? 0.36 : 0.44), weight: .semibold)
            let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            // Digits are centered on their own height, not the line box (which has room for
            // descenders), and sit a little above the middle: the bubble's body is above its tail.
            let center = rect.midY + rect.height * 0.07
            let origin = NSPoint(x: rect.midX - attributed.size().width / 2,
                                 y: center - font.capHeight / 2 + font.descender)
            NSGraphicsContext.current?.cgContext.setBlendMode(self.commentsOn ? .destinationOut : .normal)
            attributed.draw(at: origin)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Comments"
        return image
    }

    // MARK: NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        leadingToolbarItems + [.flexibleSpace, Self.sourceID, .space, Self.commentsID, .space, Self.findID] + trailingToolbarItems
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.sourceID: return sourceItem
        case Self.commentsID: return commentsItem
        case Self.findID: return findItem
        default: return nil
        }
    }

}

/// The toolbar's search field. While it is folded into its icon it does not take the keyboard where
/// it is: its text would be laid out for the narrow field. It unfolds first, then takes the keyboard.
private final class FindField: NSSearchField {
    var isFolded: () -> Bool = { false }
    var unfold: (@escaping () -> Void) -> Void = { $0() }

    override func becomeFirstResponder() -> Bool {
        guard isFolded() else { return super.becomeFirstResponder() }
        unfold { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(self)
            currentEditor()?.selectAll(nil)
        }
        return false
    }
}

/// One markdown file in its own window, owned by an `NSDocument`.
final class FolioWindowController: EditorWindowController {
    init(document: FolioDocument) {
        super.init(workspace: Workspace(single: document.files))
        windowFrameAutosaveName = "FolioDocumentWindow"
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}
