import AppKit
import FolioKit

/// The round send button of a reply or comment field: grey while empty, dark once there is text.
private final class SendButton: NSView {
    var ready = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        (ready ? NSColor.secondaryLabelColor : NSColor.separatorColor).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Send")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
        let tint = ready ? NSColor.windowBackgroundColor : NSColor.tertiaryLabelColor
        image?.tinted(tint).draw(
            in: NSRect(x: (bounds.width - 12) / 2, y: (bounds.height - 12) / 2, width: 12, height: 12)
        )
    }
}

extension NSImage {
    fileprivate func tinted(_ color: NSColor) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

/// An avatar and a rounded field with a send button: where a reply or a new comment is typed.
/// ⌘↩ sends too.
final class ReplyBoxView: NSView {
    let textView = GrowingTextView()
    var onSend: ((String) -> Void)?
    /// The field changed height, so what holds it has to lay out again.
    var onResize: (() -> Void)?

    private let avatar = AvatarView(name: "me")
    private let send = SendButton()
    private var focused = false

    init(placeholder: String) {
        super.init(frame: .zero)
        textView.placeholder = placeholder
        textView.onChange = { [weak self] in
            guard let self else { return }
            send.ready = !trimmed.isEmpty
            onResize?()
            needsDisplay = true
        }
        textView.onSubmit = { [weak self] in self?.submit() }
        textView.onFocusChange = { [weak self] focused in
            self?.focused = focused
            self?.needsDisplay = true
        }
        send.onClick = { [weak self] in self?.submit() }
        send.setAccessibilityIdentifier("send")
        send.setAccessibilityLabel("Send")
        addSubview(avatar)
        addSubview(textView)
        addSubview(send)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    var trimmed: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static let fieldInset: CGFloat = 38
    private static let sideInsets: (left: CGFloat, right: CGFloat) = (14, 40)

    private func textWidth(_ width: CGFloat) -> CGFloat {
        width - Self.fieldInset - Self.sideInsets.left - Self.sideInsets.right
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        max(36, textView.fittingHeight(width: textWidth(width)) + 18)
    }

    func layoutContent(width: CGFloat) {
        let height = fittingHeight(width: width)
        frame.size = NSSize(width: width, height: height)
        avatar.frame.origin = NSPoint(x: 0, y: 4)
        let textH = textView.fittingHeight(width: textWidth(width))
        textView.frame = NSRect(
            x: Self.fieldInset + Self.sideInsets.left,
            y: (height - textH) / 2,
            width: textWidth(width),
            height: textH
        )
        send.frame = NSRect(x: width - 31, y: height - 31, width: 26, height: 26)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let field = NSRect(x: Self.fieldInset, y: 0, width: bounds.width - Self.fieldInset, height: bounds.height)
        let path = NSBezierPath(roundedRect: field.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        path.lineWidth = focused ? 1.5 : 1
        (focused ? AnnotationStyle.accent : NSColor.separatorColor).setStroke()
        path.stroke()
    }

    func submit() {
        guard !trimmed.isEmpty else { return }
        onSend?(trimmed)
    }

    /// Empties the field once what was typed has been kept.
    func clear() {
        textView.clear()
        send.ready = false
    }
}

/// The comment text being edited in place, with Cancel and Save.
final class EditBoxView: NSView {
    let textView = GrowingTextView()
    var onSave: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onResize: (() -> Void)?

    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let save = NSButton(title: "Save", target: nil, action: nil)

    init(text: String) {
        super.init(frame: .zero)
        textView.string = text
        textView.onChange = { [weak self] in self?.onResize?() }
        textView.onSubmit = { [weak self] in self?.commit() }
        textView.onCancel = { [weak self] in self?.onCancel?() }
        for (button, id, action) in [
            (cancel, "cancel-edit", #selector(cancelClicked)), (save, "save-edit", #selector(saveClicked)),
        ] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(id)
            addSubview(button)
        }
        save.keyEquivalent = ""
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func saveClicked() { commit() }
    private func commit() { onSave?(textView.string.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private static let buttonRow: CGFloat = 24

    func fittingHeight(width: CGFloat) -> CGFloat {
        textView.fittingHeight(width: width - 14) + 12 + 6 + Self.buttonRow
    }

    func layoutContent(width: CGFloat) {
        let textH = textView.fittingHeight(width: width - 14)
        frame.size = NSSize(width: width, height: textH + 12 + 6 + Self.buttonRow)
        textView.frame = NSRect(x: 7, y: 6, width: width - 14, height: textH)
        let y = textH + 12 + 6
        save.sizeToFit()
        cancel.sizeToFit()
        save.frame.origin = NSPoint(x: width - save.frame.width, y: y)
        cancel.frame.origin = NSPoint(x: save.frame.minX - 6 - cancel.frame.width, y: y)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 0, y: 0, width: bounds.width, height: textView.frame.height + 12)
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.separatorColor.setStroke()
        path.stroke()
    }
}

/// What the buttons and fields of a card do; the controller supplies them.
struct AnnotationCardHandlers {
    var focus: (String) -> Void = { _ in }
    /// The mouse is over the card (true) or has left it (false).
    var hover: (String, Bool) -> Void = { _, _ in }
    /// Esc in the reply field: drop the focus.
    var blur: () -> Void = {}
    /// Accept a suggestion (apply it to the text).
    var accept: (String) -> Void = { _ in }
    /// Reject a suggestion or dismiss a comment.
    var resolve: (String) -> Void = { _ in }
    var saveEdit: (String, String) -> Bool = { _, _ in true }
    var reply: (String, String) -> Bool = { _, _ in true }
    /// Fold an inline card.
    var collapse: (String) -> Void = { _ in }
    /// Something was typed in the reply field: a collapsed card being looked at stays open.
    var keepOpen: (String) -> Void = { _ in }
    /// Something changed the card's height.
    var relayout: () -> Void = {}
    /// A wiki page that links to the annotation was clicked in the card.
    var openReference: (Backlink) -> Void = { _ in }
    /// The box of an open item of the card was ticked.
    var tickItem: (OpenEntry) -> Void = { _ in }
}

/// One annotation with its thread: the card in the comments pane, the one that opens next to the
/// text when the pane is closed, and the one in the text under its row (View ▸ Comments Inline).
final class AnnotationCardView: NSView {
    private(set) var annotation: Annotation
    var handlers = AnnotationCardHandlers()

    var isFocused = false {
        didSet {
            guard isFocused != oldValue else { return }
            rebuild()
            updateActions()
            handlers.relayout()
        }
    }
    /// Whether the text has its place. The card says so when it does not, or not for sure.
    var placement = AnnotationPlacement.placed {
        didSet { if placement != oldValue { rebuild() } }
    }
    /// Not found in the document, so there is nowhere to put it: parked at the end.
    var isUnanchored: Bool { placement == .missing }
    /// Open next to the text rather than in the comments pane: lifted off the page with a shadow.
    var isFloating = false {
        didSet {
            guard isFloating != oldValue else { return }
            layer?.shadowOpacity = isFloating ? 0.25 : 0
            needsDisplay = true
        }
    }

    /// In the text under its row: it can fold to one line. It has no shadow there, so what is outside
    /// it is cut off, which is how it opens and folds (`drawnHeight`).
    var isInline = false {
        didSet {
            guard isInline != oldValue else { return }
            layer?.masksToBounds = isInline || drawnHeight != nil
            rebuild()
        }
    }
    /// The height it is drawn at while it opens, folds, comes or goes; the content is laid out in full and cut off.
    var drawnHeight: CGFloat? {
        didSet {
            guard drawnHeight != oldValue else { return }
            if let drawnHeight { frame.size.height = drawnHeight }
            layer?.masksToBounds = isInline || drawnHeight != nil
            needsDisplay = true
        }
    }
    /// How far it has faded in while it comes, or out while it goes (1: not moving).
    var motionAlpha: CGFloat = 1 {
        didSet { if motionAlpha != oldValue { applyAlpha() } }
    }
    /// An accepted suggestion, on its way out: how far its check is drawn, 0 to 1 (nil: not accepted). The
    /// card's edge turns green and the check takes the place of its buttons.
    var acceptance: CGFloat? {
        didSet {
            guard acceptance != oldValue else { return }
            for button in [accept, more, collapseButton] { button?.isHidden = acceptance != nil }
            needsDisplay = true
        }
    }
    /// The dot beside the time of a card with something new from an agent, 0 (none) to 1.
    var dotLevel: CGFloat = 0 {
        didSet { if dotLevel != oldValue { needsDisplay = true } }
    }

    private func applyAlpha() {
        alphaValue = (isUnanchored ? 0.65 : 1) * motionAlpha
    }

    /// The entries from `index` on (0 is the annotation, then its replies) are new replies, `alpha` faded in
    /// and drawn `rise` points below their place. Called after `layoutContent`, which puts them in place, or
    /// keeps them where the last call put them when it lays nothing out again (`risen`).
    func moveEntries(from index: Int, alpha: CGFloat, rise: CGFloat) {
        if let risen, risen.from < entries.count {
            for entry in entries[risen.from...] {
                for view in [entry.avatar, entry.name, entry.time] + entry.bodies { view.frame.origin.y -= risen.by }
            }
        }
        risen = nil
        guard index < entries.count else { return }
        for entry in entries[index...] {
            for view in [entry.avatar, entry.name, entry.time] + entry.bodies {
                view.alphaValue = alpha
                view.frame.origin.y += rise
            }
        }
        if rise != 0 { risen = (index, rise) }
    }

    /// It lost its place in the text: it dims and says so, gently; where it goes is the pane's to show.
    func flagLost() {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let dim = CABasicAnimation(keyPath: "opacity")
        dim.fromValue = 1
        dim.toValue = alphaValue
        dim.duration = CardMotion.glide
        dim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(dim, forKey: "lost-dim")
        if let badge {
            badge.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = CardMotion.glide
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                badge.animator().alphaValue = 1
            }
        }
    }
    /// Folded to its header and one line (an inline card the reader collapsed): who wrote it, when, how
    /// many replies, and the first line of what it says. Clicking it focuses it, which opens it again.
    var isCollapsed = false {
        didSet {
            guard isCollapsed != oldValue else { return }
            rebuild()
            handlers.relayout()
        }
    }

    /// The wiki pages that link to this annotation. The card says how many while it is not in focus, and lists
    /// them (a click opens the page at the link) while it is.
    var references: [Backlink] = [] {
        didSet {
            guard references != oldValue else { return }
            rebuild()
            handlers.relayout()
        }
    }
    /// The open items that link to this annotation (`- [ ] … #waiting [Priya](folio://…)` in a page of the set),
    /// each with a box to tick. Like the references, only counted while the card is not in focus.
    var items: [OpenEntry] = [] {
        didSet {
            guard items != oldValue else { return }
            rebuild()
            handlers.relayout()
        }
    }
    /// The set's tags, for the colour and name an item's tag is shown with.
    var tags = OpenTag.defaults {
        didSet {
            guard tags != oldValue else { return }
            rebuild()
            handlers.relayout()
        }
    }
    private var itemHeading: PassthroughLabel?
    private struct ItemRow {
        let box: NSButton
        let label: PassthroughLabel
        /// The answer under its words, when it has one.
        let note: PassthroughLabel?
    }
    private var itemRows: [ItemRow] = []
    /// The open items section, an item and its answer to a line, for the self-test.
    var itemTexts: [String] { itemRows.map { $0.label.stringValue + ($0.note.map { "\n" + $0.stringValue } ?? "") } }
    /// What the references section shows, top to bottom, and the room after each: the count, or its heading
    /// and for each page its name and where in it. (One label with a line break in it drew only its first line.)
    private var referenceViews: [(view: PassthroughLabel, gap: CGFloat)] = []
    private struct ReferenceRow {
        let page: PassthroughLabel
        let context: PassthroughLabel
        let backlink: Backlink
    }
    private var referenceRows: [ReferenceRow] = []
    /// The lines of the references section, for the self-test.
    var referenceTexts: [String] { referenceViews.map(\.view.stringValue) }
    var referenceFrames: [NSRect] { referenceViews.map(\.view.frame) }
    /// The count beside a collapsed card's header, for the self-test.
    var collapsedCountText: String? { replyCount?.stringValue }

    let replyBox = ReplyBoxView(placeholder: "Reply…")
    private var editor: EditBoxView?

    private struct Entry {
        var avatar: AvatarView
        var name: PassthroughLabel
        var time: PassthroughLabel
        var bodies: [PassthroughLabel]
        /// A rule above the second body: a suggestion's comment under its summary.
        var ruled: Bool
        var isComment: Bool
    }

    private var entries: [Entry] = []
    private var badge: PassthroughLabel?
    private var accept: ClosureButton?
    private var more: ClosureButton?
    private var collapseButton: ClosureButton?
    /// A collapsed card's first line of what it says, and how many replies it has.
    private var gist: PassthroughLabel?
    private var replyCount: PassthroughLabel?
    private(set) var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    /// The mouse is over this annotation's text: its card shows what hovering it would.
    var isLinked = false {
        didSet {
            guard isLinked != oldValue else { return }
            needsDisplay = true
            updateActions()
        }
    }
    /// The menu from "more" is open: the mouse is off the card, but its button stays.
    private var isMenuOpen = false
    /// Accept and more show on the focused card and under the mouse; they keep their place when hidden.
    private var actionsShown: Bool { isFocused || isHovered || isLinked || isMenuOpen }
    /// The thread line between the entries, in card coordinates.
    private var threadLines: [CGRect] = []
    private var rules: [CGRect] = []
    /// The last layout, kept until what the card shows changes: the controller lays every card out each frame
    /// while one moves.
    private var measured = CardLayout.Measured()
    /// The entries `moveEntries` drew below their place, from which one and by how much.
    private var risen: (from: Int, by: CGFloat)?

    init(annotation: Annotation) {
        self.annotation = annotation
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.masksToBounds = false
        setAccessibilityIdentifier("annotation-card")
        setAccessibilityElement(true)
        setAccessibilityLabel(annotation.summary)
        replyBox.onSend = { [weak self] text in
            guard let self else { return }
            if handlers.reply(annotation.id, text) { replyBox.clear() }
        }
        replyBox.onResize = { [weak self] in
            guard let self else { return }
            if !replyBox.trimmed.isEmpty { handlers.keepOpen(self.annotation.id) }
            measured.forget()
            handlers.relayout()
        }
        replyBox.textView.onCancel = { [weak self] in self?.handlers.blur() }
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(_ annotation: Annotation) {
        guard annotation != self.annotation else { return }
        // An edit in progress belongs to the text it started from.
        if annotation.comment != self.annotation.comment {
            editor?.removeFromSuperview()
            editor = nil
        }
        self.annotation = annotation
        setAccessibilityLabel(annotation.summary)
        rebuild()
    }

    // MARK: building

    private func label(_ text: NSAttributedString) -> PassthroughLabel {
        PassthroughLabel(text)
    }

    private func label(_ text: String, font: NSFont, color: NSColor) -> PassthroughLabel {
        label(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
    }

    private func entry(
        name: String,
        created: String,
        bodies: [NSAttributedString],
        ruled: Bool,
        isComment: Bool = false
    ) -> Entry {
        let who = AnnotationStyle.displayName(name)
        let nameLabel = label(
            NSAttributedString(
                string: who,
                attributes: [
                    .font: AnnotationStyle.authorFont, .foregroundColor: NSColor.labelColor,
                ]
            )
        )
        let timeLabel = label(
            NSAttributedString(
                string: AnnotationStyle.time(created),
                attributes: [
                    .font: AnnotationStyle.timeFont, .foregroundColor: AnnotationStyle.metaColor,
                ]
            )
        )
        for l in [nameLabel, timeLabel] {
            l.maximumNumberOfLines = 1
            l.lineBreakMode = .byTruncatingTail
        }
        return Entry(
            avatar: AvatarView(name: name),
            name: nameLabel,
            time: timeLabel,
            bodies: bodies.map(label),
            ruled: ruled,
            isComment: isComment
        )
    }

    private func rebuild() {
        clear()
        if let note = placement.note {
            let badge = label(note, font: .systemFont(ofSize: 10), color: AnnotationStyle.metaColor)
            addSubview(badge)
            self.badge = badge
        }
        applyAlpha()
        buildEntries()
        if isCollapsed, let first = entries.first {
            buildCollapsed(first)
            replyBox.removeFromSuperview()
        } else {
            for entry in entries {
                for view in [entry.avatar, entry.name, entry.time] + entry.bodies { addSubview(view) }
            }
            buildReferences()
            buildActions()
            if isFocused { addSubview(replyBox) } else { replyBox.removeFromSuperview() }
            if let editor { addSubview(editor) }
        }
        needsLayout = true
        needsDisplay = true
    }

    /// Takes out everything `rebuild` makes. Accept and more are kept to start from (`buildActions`).
    private func clear() {
        for entry in entries {
            for view in [entry.avatar, entry.name, entry.time] + entry.bodies { view.removeFromSuperview() }
        }
        for view in [badge, accept, more, collapseButton, gist, replyCount] { view?.removeFromSuperview() }
        for reference in referenceViews { reference.view.removeFromSuperview() }
        referenceViews = []
        referenceRows = []
        itemHeading?.removeFromSuperview()
        itemHeading = nil
        for row in itemRows {
            row.box.removeFromSuperview()
            row.label.removeFromSuperview()
            row.note?.removeFromSuperview()
        }
        itemRows = []
        entries = []
        risen = nil
        measured.forget()
        badge = nil
        collapseButton = nil
        gist = nil
        replyCount = nil
    }

    /// The annotation and its replies, not in the card yet.
    private func buildEntries() {
        let primary: [NSAttributedString]
        if annotation.isComment {
            primary = [
                AnnotationStyle.markdown(
                    annotation.comment ?? "",
                    font: AnnotationStyle.bodyFont,
                    color: AnnotationStyle.bodyColor
                )
            ]
        } else {
            var texts = [
                NSAttributedString(string: annotation.summary, attributes: bodyAttributes(AnnotationStyle.bodyColor))
            ]
            if let comment = annotation.comment, !comment.isEmpty {
                texts.append(
                    AnnotationStyle.markdown(
                        comment,
                        font: AnnotationStyle.bodyFont,
                        color: AnnotationStyle.noteColor,
                        italic: true
                    )
                )
            }
            primary = texts
        }
        entries.append(
            entry(
                name: annotation.author,
                created: annotation.created,
                bodies: primary,
                ruled: !annotation.isComment && primary.count > 1,
                isComment: annotation.isComment
            )
        )
        for reply in annotation.replies ?? [] {
            entries.append(
                entry(
                    name: reply.author,
                    created: reply.created,
                    bodies: [
                        AnnotationStyle.markdown(
                            reply.body,
                            font: AnnotationStyle.bodyFont,
                            color: AnnotationStyle.bodyColor
                        )
                    ],
                    ruled: false
                )
            )
        }
    }

    /// The open card's header, and the first line of what it says where its text is.
    private func buildCollapsed(_ first: Entry) {
        for view in [first.avatar, first.name, first.time] { addSubview(view) }
        let gist = label(first.bodies.first?.attributedStringValue ?? NSAttributedString())
        gist.maximumNumberOfLines = 1
        gist.lineBreakMode = .byTruncatingTail
        gist.cell?.wraps = false
        addSubview(gist)
        self.gist = gist
        // How many replies, and the references and open items an open card would list.
        let counts = CardCounts.line(
            replies: annotation.replies?.count ?? 0,
            references: references.count,
            open: items.count
        )
        guard let counts else { return }
        let count = label("·  \(counts)", font: AnnotationStyle.timeFont, color: AnnotationStyle.metaColor)
        count.maximumNumberOfLines = 1
        count.lineBreakMode = .byTruncatingTail
        addSubview(count)
        replyCount = count
    }

    /// Below the thread: how many wiki pages link here, or, in focus, which, each as its page and where in it.
    private func buildReferences() {
        guard !references.isEmpty || !items.isEmpty else { return }
        if !isFocused {
            let count = label(
                CardCounts.line(references: references.count, open: items.count) ?? "",
                font: AnnotationStyle.timeFont,
                color: AnnotationStyle.metaColor
            )
            count.maximumNumberOfLines = 1
            addSubview(count)
            referenceViews = [(count, 4)]
            return
        }
        func heading(_ title: String) -> PassthroughLabel {
            let heading = label(
                NSAttributedString(
                    string: title,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                        .foregroundColor: AnnotationStyle.metaColor, .kern: 0.4,
                    ]
                )
            )
            heading.maximumNumberOfLines = 1
            addSubview(heading)
            return heading
        }
        buildItems(heading: heading)
        guard !references.isEmpty else { return }
        referenceViews = [(heading("REFERENCED IN"), 4)]
        for backlink in references {
            let page = label(
                backlink.page,
                font: .systemFont(ofSize: 12, weight: .medium),
                color: AnnotationStyle.accent
            )
            page.maximumNumberOfLines = 1
            page.lineBreakMode = .byTruncatingTail
            let context = label(backlink.context, font: AnnotationStyle.timeFont, color: .secondaryLabelColor)
            for view in [page, context] { addSubview(view) }
            referenceViews.append((page, 1))
            referenceViews.append((context, 6))
            referenceRows.append(ReferenceRow(page: page, context: context, backlink: backlink))
        }
    }

    /// The open items, under the references: a box, the tag, the words, and the answer if there is one.
    private func buildItems(heading: (String) -> PassthroughLabel) {
        guard !items.isEmpty else { return }
        itemHeading = heading("OPEN")
        for (index, entry) in items.enumerated() {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(itemTicked(_:)))
            box.tag = index
            addSubview(box)
            let tag = OpenTag.find(entry.item.tag, in: tags)
            let text = NSMutableAttributedString(
                string: tag.label.uppercased() + "  ",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9.5, weight: .bold), .foregroundColor: tag.color,
                ]
            )
            text.append(
                NSAttributedString(
                    string: entry.item.text,
                    attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]
                )
            )
            let row = label(text)
            addSubview(row)
            let note = entry.item.note.map { label($0, font: AnnotationStyle.timeFont, color: .secondaryLabelColor) }
            if let note { addSubview(note) }
            itemRows.append(ItemRow(box: box, label: row, note: note))
        }
    }

    @objc private func itemTicked(_ sender: NSButton) {
        // The row goes once the tick is in the file. Until then the item is open.
        sender.state = .off
        guard items.indices.contains(sender.tag) else { return }
        handlers.tickItem(items[sender.tag])
    }

    /// Ticks the open item at `index` (what its box does).
    func tickItem(at index: Int) {
        guard itemRows.indices.contains(index) else { return }
        itemTicked(itemRows[index].box)
    }

    /// Opens the wiki page of the reference at `index` (what a click on its row does).
    func openReference(at index: Int) {
        guard referenceRows.indices.contains(index) else { return }
        handlers.openReference(referenceRows[index].backlink)
    }

    private func bodyAttributes(_ color: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 18
        return [.font: AnnotationStyle.bodyFont, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    private func buildActions() {
        let isComment = annotation.isComment
        let accept = ClosureButton(
            symbol: "checkmark",
            description: isComment ? "Resolve" : "Accept",
            identifier: "accept"
        )
        accept.onClick = { [weak self] in
            guard let self else { return }
            if annotation.isComment { handlers.resolve(annotation.id) } else { handlers.accept(annotation.id) }
        }
        accept.isEnabled = placement.canAccept(annotation.kind)
        let more = ClosureButton(symbol: "ellipsis", description: "More", identifier: "more")
        more.onClick = { [weak self, weak more] in
            guard let self, let more else { return }
            showMenu(from: more)
        }
        // Start where the buttons being replaced were, so a rebuild neither flashes nor skips the fade.
        let start = self.accept?.alphaValue ?? (actionsShown ? 1 : 0)
        accept.alphaValue = start
        more.alphaValue = start
        addSubview(accept)
        addSubview(more)
        self.accept = accept
        self.more = more
        guard isInline else { return }
        let collapse = ClosureButton(symbol: "chevron.up", description: "Collapse", identifier: "collapse")
        collapse.onClick = { [weak self] in
            guard let self else { return }
            handlers.collapse(annotation.id)
        }
        collapse.alphaValue = start
        addSubview(collapse)
        collapseButton = collapse
    }

    private func updateActions() {
        let alpha: CGFloat = actionsShown ? 1 : 0
        let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for button in [accept, more, collapseButton] {
            guard let button else { continue }
            if fade {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    button.animator().alphaValue = alpha
                }
            } else {
                button.alphaValue = alpha
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    /// Whether the mouse is over the card, read from where it is now: a card that scrolls or is
    /// moved from under a still mouse is never told the mouse left it.
    func syncHover() {
        var inside = false
        if let window { inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
        guard inside != isHovered else { return }
        isHovered = inside
        updateActions()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateActions()
        handlers.hover(annotation.id, true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateActions()
        handlers.hover(annotation.id, false)
    }

    private func showMenu(from button: NSView) {
        let menu = NSMenu()
        let edit = menu.addItem(withTitle: "Edit comment", action: #selector(editComment), keyEquivalent: "")
        edit.target = self
        let delete = menu.addItem(withTitle: "Delete", action: #selector(deleteAnnotation), keyEquivalent: "")
        delete.target = self
        isMenuOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
        isMenuOpen = false
        updateActions()
    }

    @objc private func deleteAnnotation() { handlers.resolve(annotation.id) }

    @objc func editComment() {
        guard editor == nil else { return }
        let box = EditBoxView(text: annotation.comment ?? "")
        box.onResize = { [weak self] in
            self?.measured.forget()
            self?.handlers.relayout()
        }
        box.onCancel = { [weak self] in self?.endEdit() }
        box.onSave = { [weak self] text in
            guard let self else { return }
            if handlers.saveEdit(annotation.id, text) { endEdit() }
        }
        editor = box
        rebuild()
        handlers.relayout()
        window?.makeFirstResponder(box.textView)
    }

    private func endEdit() {
        editor?.removeFromSuperview()
        editor = nil
        rebuild()
        handlers.relayout()
    }

    // MARK: layout

    private static let mainX = AnnotationStyle.cardPadding + AnnotationStyle.avatarSize + 10

    /// Lays the card out at `width` and sets its size; returns the height. Laid out at this width before and
    /// unchanged since, it only takes its size again (`measured`).
    @discardableResult
    func layoutContent(width: CGFloat) -> CGFloat {
        if let height = measured.height(at: width) {
            let size = NSSize(width: width, height: drawnHeight ?? height)
            if frame.size != size {
                frame.size = size
                needsDisplay = true
            }
            return height
        }
        let height = measure(width: width)
        measured.keep(height, at: width)
        return height
    }

    private func measure(width: CGFloat) -> CGFloat {
        let pad = AnnotationStyle.cardPadding
        if isCollapsed, let first = entries.first, let gist {
            return layoutCollapsed(first, gist, width: width)
        }
        let mainW = width - pad - Self.mainX
        var y = pad
        threadLines = []
        rules = []
        // Every entry goes in its place again.
        risen = nil

        if let badge {
            badge.frame = NSRect(x: pad, y: y, width: width - 2 * pad, height: 13)
            y += 13 + 6
        }

        for (index, entry) in entries.enumerated() {
            let top = y
            entry.avatar.frame.origin = NSPoint(x: pad, y: top)

            entry.name.sizeToFit()
            entry.time.sizeToFit()
            let actionsW: CGFloat = index == 0 ? (collapseButton == nil ? 48 : 70) : 0
            let nameW = min(entry.name.frame.width, mainW - actionsW - entry.time.frame.width - 6)
            entry.name.frame = NSRect(x: Self.mainX, y: top, width: max(nameW, 20), height: entry.name.frame.height)
            entry.time.frame = NSRect(
                x: entry.name.frame.maxX + 6,
                y: top + 2,
                width: entry.time.frame.width,
                height: entry.time.frame.height
            )

            let bodiesEnd = layoutBodies(of: entry, editor: index == 0 ? editor : nil, from: top + 20, width: mainW)
            let bottom = max(top + AnnotationStyle.avatarSize, bodiesEnd - 2)

            let isLast = index == entries.count - 1
            if !isLast {
                addThreadLine(from: top + 34, to: bottom + 12 - 4)
            } else if isFocused {
                // On to the reply field, or only to the references, which start at the card's edge.
                addThreadLine(from: top + 34, to: bottom + 12 + (referenceViews.isEmpty && itemRows.isEmpty ? 6 : -4))
            }
            y = bottom + (isLast && !isFocused ? 0 : 12)
        }

        if !referenceViews.isEmpty || !itemRows.isEmpty { y = layoutReferences(from: y, width: width) }

        if let accept, let more {
            more.frame = NSRect(x: width - pad - 22, y: pad - 1, width: 22, height: 22)
            accept.frame = NSRect(x: more.frame.minX - 22, y: pad - 1, width: 22, height: 22)
            collapseButton?.frame = NSRect(x: accept.frame.minX - 22, y: pad - 1, width: 22, height: 22)
        }

        if isFocused {
            replyBox.layoutContent(width: width - 2 * pad)
            replyBox.frame.origin = NSPoint(x: pad, y: y)
            y += replyBox.frame.height
        }

        let height = y + pad
        frame.size = NSSize(width: width, height: drawnHeight ?? height)
        needsDisplay = true
        return height
    }

    private func addThreadLine(from top: CGFloat, to bottom: CGFloat) {
        guard bottom > top else { return }
        threadLines.append(CGRect(x: AnnotationStyle.cardPadding + 13, y: top, width: 1, height: bottom - top))
    }

    /// Places what an entry says from `y` down, with `editor` in the place of the comment it edits; returns where it
    /// ends.
    private func layoutBodies(of entry: Entry, editor: EditBoxView?, from y: CGFloat, width: CGFloat) -> CGFloat {
        var y = y
        func place(_ editor: EditBoxView) {
            editor.layoutContent(width: width)
            editor.frame.origin = NSPoint(x: Self.mainX, y: y)
            y += editor.frame.height + 2
        }
        // A comment is all its annotation says; a suggestion's comes after its summary.
        let commentIndex = entry.isComment ? 0 : 1
        for (index, body) in entry.bodies.enumerated() {
            if entry.ruled, index == 1 {
                rules.append(CGRect(x: Self.mainX, y: y + 2, width: width, height: 1))
                y += 7
            }
            if let editor, index == commentIndex {
                body.isHidden = true
                place(editor)
                continue
            }
            body.isHidden = false
            let height = AnnotationStyle.height(of: body.attributedStringValue, width: width)
            body.frame = NSRect(x: Self.mainX, y: y, width: width, height: height)
            y += height + 2
        }
        // A suggestion with no comment still offers to add one while editing.
        if let editor, !entry.isComment, entry.bodies.count == 1 { place(editor) }
        return y
    }

    /// Places a rule, then the count, or the pages that link here and the open items; returns where they end.
    private func layoutReferences(from y: CGFloat, width: CGFloat) -> CGFloat {
        let pad = AnnotationStyle.cardPadding
        let top = y + (isFocused ? 0 : 10)
        rules.append(CGRect(x: pad, y: top, width: width - 2 * pad, height: 1))
        var below = top + 9
        for (view, gap) in referenceViews {
            let h = AnnotationStyle.height(of: view.attributedStringValue, width: width - 2 * pad)
            view.frame = NSRect(x: pad, y: below, width: width - 2 * pad, height: h)
            below += h + gap
        }
        // The last row's room is the card's, below.
        if let last = referenceViews.last { below -= last.gap - 4 }
        if let itemHeading {
            let h = AnnotationStyle.height(of: itemHeading.attributedStringValue, width: width - 2 * pad)
            itemHeading.frame = NSRect(
                x: pad,
                y: below + (referenceViews.isEmpty ? 0 : 6),
                width: width - 2 * pad,
                height: h
            )
            below = itemHeading.frame.maxY + 4
        }
        for row in itemRows {
            let labelW = width - 2 * pad - 22
            let h = AnnotationStyle.height(of: row.label.attributedStringValue, width: labelW)
            row.box.frame = NSRect(x: pad, y: below, width: 16, height: 16)
            row.label.frame = NSRect(x: pad + 22, y: below, width: labelW, height: h)
            var bottom = below + max(h, 16)
            if let note = row.note {
                let noteH = AnnotationStyle.height(of: note.attributedStringValue, width: labelW)
                note.frame = NSRect(x: pad + 22, y: row.label.frame.maxY + 1, width: labelW, height: noteH)
                bottom = max(bottom, note.frame.maxY)
            }
            below = bottom + 4
        }
        return below - 4 + (isFocused ? 12 : 0)
    }

    /// How tall a collapsed card is: its header and one line of text, padded as the open card's is.
    static let collapsedHeight: CGFloat = 62

    /// The open card cut short: its header where it is (avatar, name, time, and how many replies), and
    /// the first line of what it says where its text starts. Opening it only shows what is below.
    private func layoutCollapsed(_ first: Entry, _ gist: PassthroughLabel, width: CGFloat) -> CGFloat {
        let pad = AnnotationStyle.cardPadding
        let mainW = width - pad - Self.mainX
        first.avatar.frame.origin = NSPoint(x: pad, y: pad)
        first.name.sizeToFit()
        first.time.sizeToFit()
        let nameW = min(first.name.frame.width, mainW / 2)
        first.name.frame = NSRect(x: Self.mainX, y: pad, width: max(nameW, 20), height: first.name.frame.height)
        first.time.frame = NSRect(
            x: first.name.frame.maxX + 6,
            y: pad + 2,
            width: first.time.frame.width,
            height: first.time.frame.height
        )
        if let replyCount {
            replyCount.sizeToFit()
            let x = first.time.frame.maxX + 6
            replyCount.frame = NSRect(
                x: x,
                y: pad + 2,
                width: max(20, min(replyCount.frame.width, width - pad - x)),
                height: replyCount.frame.height
            )
        }
        gist.frame = NSRect(x: Self.mainX, y: pad + 20, width: mainW, height: 18)
        threadLines = []
        rules = []
        frame.size = NSSize(width: width, height: drawnHeight ?? Self.collapsedHeight)
        needsDisplay = true
        return Self.collapsedHeight
    }

    override func layout() {
        super.layout()
        if frame.width > 0 { layoutContent(width: frame.width) }
    }

    // MARK: drawing and events

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        (isFloating ? AnnotationStyle.floatFill : AnnotationStyle.cardFill).setFill()
        path.fill()
        if let acceptance {
            path.lineWidth = 1.5
            NSColor.systemGreen.withAlphaComponent(min(1, 2 * acceptance)).setStroke()
            path.stroke()
            drawCheck(acceptance)
        } else if isFocused {
            path.lineWidth = 1
            AnnotationStyle.accent.setStroke()
            path.stroke()
        } else if isHovered || isLinked {
            path.lineWidth = 1
            AnnotationStyle.accent.withAlphaComponent(0.4).setStroke()
            path.stroke()
        }
        // After the time, or after a collapsed card's counts beside it.
        if dotLevel > 0, let after = replyCount ?? entries.first?.time {
            AnnotationStyle.accent.withAlphaComponent(dotLevel).setFill()
            let size: CGFloat = 6 * (0.6 + 0.4 * dotLevel)
            NSBezierPath(
                ovalIn: NSRect(
                    x: after.frame.maxX + 6 + (6 - size) / 2,
                    y: after.frame.midY - size / 2,
                    width: size,
                    height: size
                )
            ).fill()
        }
        NSColor.separatorColor.setFill()
        // Opening or folding in the text, the card is its header and text sliding: the thread line and the
        // rules under them would be cut off at the moving edge. In the pane a card only grows (a reply, its
        // reply field), and its thread stays.
        guard drawnHeight == nil || !isInline else { return }
        for line in threadLines { line.fill() }
        for rule in rules { rule.fill() }
    }

    /// The check of an accepted suggestion where its buttons were: a green disc, and the tick drawn
    /// across it as `progress` goes from 0 to 1.
    private func drawCheck(_ progress: CGFloat) {
        let pad = AnnotationStyle.cardPadding
        let size: CGFloat = 20
        let disc = NSRect(x: bounds.width - pad - size, y: pad, width: size, height: size)
        let grown = min(1, progress * 2)
        NSColor.systemGreen.setFill()
        NSBezierPath(ovalIn: disc.insetBy(dx: size / 2 * (1 - grown), dy: size / 2 * (1 - grown))).fill()
        // The tick, in two strokes: down to the corner, then up; drawn as far as `progress` has got.
        let points = [
            NSPoint(x: disc.minX + 5.5, y: disc.midY + 0.5), NSPoint(x: disc.minX + 8.5, y: disc.midY + 3.5),
            NSPoint(x: disc.maxX - 5, y: disc.midY - 3.5),
        ]
        let lengths = [
            hypot(points[1].x - points[0].x, points[1].y - points[0].y),
            hypot(points[2].x - points[1].x, points[2].y - points[1].y),
        ]
        var left = (lengths[0] + lengths[1]) * max(0, progress * 1.4 - 0.4)
        guard left > 0 else { return }
        let tick = NSBezierPath()
        tick.move(to: points[0])
        for (index, length) in lengths.enumerated() {
            let part = min(1, left / length)
            tick.line(
                to: NSPoint(
                    x: points[index].x + (points[index + 1].x - points[index].x) * part,
                    y: points[index].y + (points[index + 1].y - points[index].y) * part
                )
            )
            left -= length
            if left <= 0 { break }
        }
        tick.lineWidth = 2
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.setStroke()
        tick.stroke()
    }

    /// What opens a link clicked in a card; the self-test swaps it.
    static var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Only these schemes open: an agent wrote the text. Of folio:// only the links to an annotation or a
    /// passage, which show a file and focus the annotation or select the text and nothing else.
    private static let linkSchemes: Set<String> = ["http", "https", "mailto"]

    private static func opens(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return linkSchemes.contains(scheme)
            || (scheme == "folio" && (url.host == "annotation" || url.host == "passage"))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let row = referenceRows.firstIndex(where: { $0.page.frame.union($0.context.frame).contains(point) }) {
            openReference(at: row)
            return
        }
        let bodies = entries.flatMap(\.bodies)
        if let url = bodies.lazy.compactMap({ $0.link(at: point, in: self) }).first {
            if Self.opens(url) { Self.openLink(url) }
            return
        }
        handlers.focus(annotation.id)
        if isFocused { window?.makeFirstResponder(replyBox.textView) }
    }

    override var allowsVibrancy: Bool { false }
}

/// The form for a new comment: a title and a reply-style field. It sits in the comments pane
/// among the cards, or next to the text when the pane is closed.
final class NewCommentView: NSView {
    let field = ReplyBoxView(placeholder: "Add a comment…")
    var onSend: ((String) -> Void)? {
        didSet { field.onSend = onSend }
    }
    var onCancel: (() -> Void)? {
        didSet { field.textView.onCancel = onCancel }
    }
    var onResize: (() -> Void)?

    private let title = PassthroughLabel(
        NSAttributedString(
            string: "New comment",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor,
            ]
        )
    )

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.masksToBounds = false
        setAccessibilityIdentifier("new-comment")
        addSubview(title)
        addSubview(field)
        field.onResize = { [weak self] in self?.onResize?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// Next to the text rather than among the cards, so it is lifted off the page with a shadow.
    var isFloating = false {
        didSet {
            layer?.shadowOpacity = isFloating ? 0.25 : 0
            needsDisplay = true
        }
    }

    @discardableResult
    func layoutContent(width: CGFloat) -> CGFloat {
        let pad = AnnotationStyle.cardPadding
        title.sizeToFit()
        title.frame.origin = NSPoint(x: pad, y: pad)
        field.layoutContent(width: width - 2 * pad)
        field.frame.origin = NSPoint(x: pad, y: pad + title.frame.height + 8)
        let height = field.frame.maxY + pad
        frame.size = NSSize(width: width, height: height)
        needsDisplay = true
        return height
    }

    override func layout() {
        super.layout()
        if frame.width > 0 { layoutContent(width: frame.width) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        (isFloating ? AnnotationStyle.floatFill : AnnotationStyle.cardFill).setFill()
        path.fill()
        path.lineWidth = 1
        AnnotationStyle.accent.setStroke()
        path.stroke()
    }
}
