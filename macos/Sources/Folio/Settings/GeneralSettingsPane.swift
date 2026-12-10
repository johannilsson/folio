import AppKit
import FolioKit

/// Settings ▸ General: whether comments sit in the text when the comments pane is closed, the same choice as
/// View ▸ Comments Inline (`EditorWindowController.setCommentsInline`).
@MainActor
final class GeneralSettingsPane: NSViewController {
    private let inlineBox = NSButton(checkboxWithTitle: "Show comments inline", target: nil, action: nil)

    override func loadView() {
        inlineBox.target = self
        inlineBox.action = #selector(toggleInline(_:))
        let grid = SettingsLayout.grid([
            [SettingsLayout.label("Comments:"), inlineBox],
            [NSGridCell.emptyContentView, SettingsLayout.note(
                "With the comments pane closed, every comment sits in the text under the line it is about, "
                    + "instead of only the one in focus beside it. Also in View ▸ Comments Inline (⌥⌘I).")],
        ])
        view = SettingsLayout.page(grid)
    }

    /// The box, as the choice is kept (the View menu may have changed it).
    func refresh() {
        _ = view
        inlineBox.state = AppConfig.commentsInline ? .on : .off
    }

    /// The box, as it is shown.
    var inlineShown: Bool { inlineBox.state == .on }

    /// Ticks or unticks the box, as a click does.
    func setInline(_ on: Bool) {
        inlineBox.state = on ? .on : .off
        toggleInline(nil)
    }

    @objc private func toggleInline(_ sender: Any?) {
        EditorWindowController.setCommentsInline(inlineBox.state == .on)
    }
}
