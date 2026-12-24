import AppKit
import FolioKit

/// Settings ▸ General: the theme, kept as it is chosen and every open window drawn again in it
/// (`SettingsWindowController.apply(theme:)`); and whether comments sit in the text when the comments pane
/// is closed, the same choice as View ▸ Comments Inline (`EditorWindowController.setCommentsInline`).
@MainActor
final class GeneralSettingsPane: NSViewController {
    private let themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let inlineBox = NSButton(checkboxWithTitle: "Show comments inline", target: nil, action: nil)

    override func loadView() {
        themePopup.addItems(withTitles: Tokens.themes.map(\.name))
        themePopup.target = self
        themePopup.action = #selector(chooseTheme(_:))
        inlineBox.target = self
        inlineBox.action = #selector(toggleInline(_:))
        let grid = SettingsLayout.grid([
            [SettingsLayout.label("Theme:"), themePopup],
            [SettingsLayout.label("Comments:"), inlineBox],
            [
                NSGridCell.emptyContentView,
                SettingsLayout.note(
                    "With the comments pane closed, every comment sits in the text under the line it is about, "
                        + "instead of only the one in focus beside it. Also in View ▸ Comments Inline (⌥⌘I)."
                ),
            ],
        ])
        view = SettingsLayout.page(grid)
    }

    /// The theme and the box, as they are kept (the View menu may have changed the box).
    func refresh() {
        _ = view
        themePopup.selectItem(at: Tokens.themes.firstIndex(of: AppConfig.theme) ?? 0)
        inlineBox.state = AppConfig.commentsInline ? .on : .off
    }

    /// The theme the pop-up shows.
    var shownTheme: Theme { Tokens.themes[max(0, themePopup.indexOfSelectedItem)] }

    /// Picks a theme, as the reader does, and keeps it.
    func choose(theme: Theme) {
        _ = view
        themePopup.selectItem(at: Tokens.themes.firstIndex(of: theme) ?? 0)
        chooseTheme(nil)
    }

    @objc private func chooseTheme(_ sender: Any?) { SettingsWindowController.apply(theme: shownTheme) }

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
