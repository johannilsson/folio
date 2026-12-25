import AppKit
import FolioKit

/// An open run of changes since the last commit, where it is on screen and what its card says
/// (`AnnotationSurface.onChanges`).
struct ChangeAnchor: Equatable {
    let id: Int
    let kind: LineChange.Kind
    let top: Double
    let bottom: Double
    let left: Double
    /// Where the run starts in the file: its order among the annotations' cards.
    let from: Int
    let line: Int
    /// Which of the file's runs this is (from 1), and how many there are.
    let number: Int
    let total: Int
    let summary: String
    let state: State

    /// Whether and how the run is explained.
    enum State: Equatable {
        case unreviewed
        /// By the suggestion of this author, accepted.
        case accepted(by: String)
        /// The reader kept it; `mark` is the sidecar entry that says so.
        case reviewed(mark: String?)
    }
}

/// A small button for a change card: filled for the main action, outlined for the others.
private final class ChangeButton: NSButton {
    var onClick: (() -> Void)?

    init(_ title: String, filled: Bool = false) {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        target = self
        action = #selector(fire)
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: filled ? .semibold : .regular),
                .foregroundColor: filled ? NSColor.white : NSColor.labelColor,
            ]
        )
        if filled {
            layer?.backgroundColor = AnnotationStyle.accent.cgColor
        } else {
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        sizeToFit()
        frame.size = NSSize(width: frame.width + 18, height: 24)
        setAccessibilityIdentifier("change-" + title.lowercased().replacingOccurrences(of: "…", with: ""))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The card of an open change in the comments pane, at the height of its run, as plain as the cards of the
/// annotations around it: what changed, and Keep (or Unreview), Revert and Comment.
final class ChangeCardView: NSView {
    private(set) var change: ChangeAnchor
    var onKeep: (() -> Void)?
    var onUnreview: (() -> Void)?
    var onRevert: (() -> Void)?
    var onComment: (() -> Void)?

    private let dot = NSView()
    private let title = PassthroughLabel(
        NSAttributedString(
            string: "Changed since HEAD",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor,
            ]
        )
    )
    private let place = PassthroughLabel(NSAttributedString(string: ""))
    private let summary = PassthroughLabel(NSAttributedString(string: ""))
    /// Where the change came from, when something explains it.
    private let provenance = PassthroughLabel(NSAttributedString(string: ""))
    private let keep = ChangeButton("Keep", filled: true)
    private let unreview = ChangeButton("Unreview")
    private let revert = ChangeButton("Revert")
    private let comment = ChangeButton("Comment…")

    init(_ change: ChangeAnchor) {
        self.change = change
        super.init(frame: .zero)
        wantsLayer = true
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        for view in [dot, title, place, summary, provenance, keep, unreview, revert, comment] { addSubview(view) }
        keep.onClick = { [weak self] in self?.onKeep?() }
        unreview.onClick = { [weak self] in self?.onUnreview?() }
        revert.onClick = { [weak self] in self?.onRevert?() }
        comment.onClick = { [weak self] in self?.onComment?() }
        setAccessibilityIdentifier("change-card")
        update(change)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// While the card opens, grows, shrinks or closes it is cut off at this height, as an annotation's card is
    /// (`AnnotationCardView.drawnHeight`).
    var drawnHeight: CGFloat? {
        didSet {
            guard drawnHeight != oldValue else { return }
            if let drawnHeight { frame.size.height = drawnHeight }
            layer?.masksToBounds = drawnHeight != nil
        }
    }

    /// A card on its way out takes no more clicks or hovers.
    func detach() {
        onHover = nil
        onFocus = nil
        onKeep = nil
        onUnreview = nil
        onRevert = nil
        onComment = nil
        isHovered = false
    }

    /// How faded in or out it is.
    var motionAlpha: CGFloat = 1 {
        didSet { if motionAlpha != oldValue { alphaValue = motionAlpha } }
    }

    /// The card's mark is its change's bar.
    private var color: NSColor { AnnotationStyle.bar(change.kind, isHovered ? .strong : .rest) }

    func update(_ change: ChangeAnchor) {
        self.change = change
        dot.layer?.backgroundColor = color.cgColor
        place.attributedStringValue = NSAttributedString(
            string: "\(change.number) of \(change.total)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        summary.attributedStringValue = NSAttributedString(
            string: change.summary.prefix(1).uppercased() + change.summary.dropFirst() + " · line \(change.line)",
            attributes: [.font: AnnotationStyle.bodyFont, .foregroundColor: NSColor.secondaryLabelColor]
        )
        let says: String? =
            switch change.state {
            case .unreviewed: nil
            case .accepted(let author): "Accepted suggestion by \(author)"
            case .reviewed: "Reviewed"
            }
        provenance.isHidden = says == nil
        provenance.attributedStringValue = NSAttributedString(
            string: says ?? "",
            attributes: [.font: AnnotationStyle.bodyFont, .foregroundColor: NSColor.secondaryLabelColor]
        )
        // A deletion has no text now to comment on.
        comment.isEnabled = change.kind != .deleted
        comment.alphaValue = comment.isEnabled ? 1 : 0.4
        needsDisplay = true
    }

    /// Lays the card out at `width`; returns its height.
    @discardableResult
    func layoutContent(width: CGFloat) -> CGFloat {
        let pad = AnnotationStyle.cardPadding
        dot.frame = NSRect(x: pad, y: pad + 4, width: 8, height: 8)
        title.sizeToFit()
        title.frame.origin = NSPoint(x: pad + 16, y: pad)
        place.sizeToFit()
        place.frame.origin = NSPoint(x: width - pad - place.frame.width, y: pad + 1)
        summary.sizeToFit()
        summary.frame.origin = NSPoint(x: pad, y: title.frame.maxY + 6)
        var bottom = summary.frame.maxY
        if !provenance.isHidden {
            provenance.sizeToFit()
            provenance.frame.origin = NSPoint(x: pad, y: bottom + 2)
            bottom = provenance.frame.maxY
        }
        // Keep for a change nothing explains, Unreview for one the reader kept, neither for one a suggestion explains.
        var actions: [ChangeButton] = [revert, comment]
        switch change.state {
        case .unreviewed: actions.insert(keep, at: 0)
        case .reviewed: actions.insert(unreview, at: 0)
        case .accepted: break
        }
        for button in [keep, unreview, revert, comment] {
            button.isHidden = !isFocused || !actions.contains { $0 === button }
        }
        var height = bottom + pad
        if isFocused {
            var x = pad
            let y = bottom + 10
            for button in actions {
                button.frame.origin = NSPoint(x: x, y: y)
                x = button.frame.maxX + 8
            }
            height = revert.frame.maxY + pad
        }
        frame.size = NSSize(width: width, height: drawnHeight ?? height)
        needsDisplay = true
        return height
    }

    /// The card was clicked: it shows its actions, and its edge, as an annotation's card in focus does.
    var isFocused = false {
        didSet { if isFocused != oldValue { needsDisplay = true } }
    }
    /// The card was clicked.
    var onFocus: (() -> Void)?

    override func mouseDown(with event: NSEvent) { onFocus?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The mouse is over the card, or over its run in the text: the edge shows, as an annotation's does.
    var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    /// The mouse went onto the card or off it.
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        AnnotationStyle.cardFill.setFill()
        path.fill()
        if isFocused || isHovered {
            path.lineWidth = 1
            AnnotationStyle.accent.withAlphaComponent(isFocused ? 1 : 0.4).setStroke()
            path.stroke()
        }
    }
}
