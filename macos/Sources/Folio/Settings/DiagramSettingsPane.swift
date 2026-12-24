import AppKit
import FolioKit

/// Settings ▸ Diagrams: how PlantUML blocks are drawn. A pop-up picks off, a command on this Mac or a
/// server; the field for that choice says which, and the line under them says what it does or what is
/// missing (`PlantUMLSettings.hint`). A change is kept and every open preview draws its blocks again when
/// the pop-up changes, Return is pressed in a field, or a field is left (also by changing tab or closing the window).
@MainActor
final class DiagramSettingsPane: NSViewController, NSTextFieldDelegate {
    private static let modes: [(PlantUMLSettings.Mode, String)] = [
        (.off, "Off"), (.command, "A command on this Mac"), (.server, "A PlantUML server"),
    ]
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let commandField = NSTextField(string: "")
    private let serverField = NSTextField(string: "")
    private let hint = SettingsLayout.note()

    override func loadView() {
        popup.addItems(withTitles: Self.modes.map(\.1))
        popup.target = self
        popup.action = #selector(apply(_:))
        commandField.placeholderString = PlantUMLSettings.defaultCommand + "   (or: java -jar /path/to/plantuml.jar)"
        serverField.placeholderString = "https://plantuml.example.com/plantuml"
        for field in [commandField, serverField] {
            field.delegate = self
            field.target = self
            field.action = #selector(apply(_:))
        }
        let grid = SettingsLayout.grid([
            [SettingsLayout.label("Draw PlantUML with:"), popup],
            [SettingsLayout.label("Command:"), commandField],
            [SettingsLayout.label("Server:"), serverField],
            [NSGridCell.emptyContentView, hint],
        ])
        view = SettingsLayout.page(grid)
    }

    /// The tab, with the settings as they are kept.
    func refresh() {
        _ = view
        fill(AppConfig.plantuml)
        update()
    }

    /// The settings as the tab shows them.
    var shown: PlantUMLSettings {
        PlantUMLSettings(
            mode: Self.modes[max(0, popup.indexOfSelectedItem)].0,
            command: commandField.stringValue,
            server: serverField.stringValue
        )
    }

    /// The line under the settings, as it is shown.
    var hintText: String { hint.stringValue }

    /// Picks a mode and fills its field, as the reader does, and keeps it.
    func choose(_ settings: PlantUMLSettings) {
        _ = view
        fill(settings)
        apply(nil)
    }

    private func fill(_ settings: PlantUMLSettings) {
        popup.selectItem(at: Self.modes.firstIndex { $0.0 == settings.mode } ?? 0)
        commandField.stringValue = settings.command
        serverField.stringValue = settings.server
    }

    /// Only the field of the chosen way can be typed in; the hint follows what is typed.
    private func update() {
        let settings = shown
        commandField.isEnabled = settings.mode == .command
        serverField.isEnabled = settings.mode == .server
        hint.stringValue = settings.hint(path: ProcessInfo.processInfo.environment["PATH"]) {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    @objc private func apply(_ sender: Any?) {
        update()
        Self.save(shown)
    }

    func controlTextDidChange(_ obj: Notification) { update() }
    func controlTextDidEndEditing(_ obj: Notification) { apply(nil) }

    /// Keeps `settings` and, when they change how diagrams are drawn, draws the blocks of every open
    /// preview again.
    static func save(_ settings: PlantUMLSettings) {
        guard settings != AppConfig.plantuml else { return }
        let before = AppConfig.plantuml.renderer
        AppConfig.plantuml = settings
        guard settings.renderer != before else { return }
        for window in NSApp.windows {
            (window.windowController as? EditorWindowController)?.scrollHost.preview.plantUMLChanged()
        }
    }
}
