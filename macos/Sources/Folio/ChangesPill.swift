import AppKit

/// The toolbar's count of the changes since the last commit that nothing explains yet; clicking it goes to the
/// next. It takes no room with none.
final class ChangesPill: NSButton {
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            isHidden = count == 0
            attributedTitle = Self.title(count)
            invalidateIntrinsicContentSize()
        }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        isHidden = true
        setAccessibilityIdentifier("changes-pill")
        toolTip = "Open the next change since the last commit"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private static func title(_ count: Int) -> NSAttributedString {
        NSAttributedString(
            string: "\(count) unreviewed",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: AnnotationStyle.accent,
            ]
        )
    }

    /// The tint is drawn here, each time, and not set once on the layer: a colour of the theme resolved at creation
    /// would stay the one the window opened with when the theme or the appearance changes.
    override func draw(_ dirtyRect: NSRect) {
        AnnotationStyle.accent.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        super.draw(dirtyRect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        guard count > 0 else { return .zero }
        let width = attributedTitle.size().width
        return NSSize(width: ceil(width) + 22, height: 22)
    }
}
