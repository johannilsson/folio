import AppKit

/// The toolbar's count of the changes since the last commit, with the shortcut that goes to the next. It takes
/// no room with none.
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
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.16).cgColor
        isHidden = true
        setAccessibilityIdentifier("changes-pill")
        toolTip = "Open the next change since the last commit"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func title(_ count: Int) -> NSAttributedString {
        NSAttributedString(string: count == 1 ? "1 change" : "\(count) changes", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.systemOrange.blended(withFraction: 0.35, of: .labelColor) ?? .systemOrange,
        ])
    }

    override var intrinsicContentSize: NSSize {
        guard count > 0 else { return .zero }
        let width = attributedTitle.size().width
        return NSSize(width: ceil(width) + 22, height: 22)
    }
}
