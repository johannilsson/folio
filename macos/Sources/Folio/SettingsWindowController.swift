import AppKit
import FolioKit

/// Folio ▸ Settings… (⌘,): how PlantUML blocks are drawn. A pop-up picks off, a command on this Mac or a
/// server; the field for that choice says which, and the line under them says what it does or what is
/// missing (`PlantUMLSettings.hint`). A change is kept and every open preview draws its blocks again when
/// the pop-up changes, Return is pressed in a field, a field is left or the window is closed.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private static let modes: [(PlantUMLSettings.Mode, String)] = [
        (.off, "Off"), (.command, "A command on this Mac"), (.server, "A PlantUML server"),
    ]
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let commandField = NSTextField(string: "")
    private let serverField = NSTextField(string: "")
    private let hint = NSTextField(wrappingLabelWithString: "")

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        super.init(window: window)
        window.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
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
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 360

        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        let grid = NSGridView(views: [
            [label("Draw PlantUML with:"), popup],
            [label("Command:"), commandField],
            [label("Server:"), serverField],
            [NSGridCell.emptyContentView, hint],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.column(at: 1).width = 360
        grid.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        window?.contentView = content
    }

    /// Brings the window forward with the settings as they are kept.
    func show() {
        fill(AppConfig.plantuml)
        refresh()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
    }

    /// The settings as the window shows them.
    var shown: PlantUMLSettings {
        PlantUMLSettings(mode: Self.modes[max(0, popup.indexOfSelectedItem)].0,
                         command: commandField.stringValue, server: serverField.stringValue)
    }

    /// The line under the settings, as it is shown.
    var hintText: String { hint.stringValue }

    /// Picks a mode and fills its field, as the reader does, and keeps it.
    func choose(_ settings: PlantUMLSettings) {
        fill(settings)
        apply(nil)
    }

    private func fill(_ settings: PlantUMLSettings) {
        popup.selectItem(at: Self.modes.firstIndex { $0.0 == settings.mode } ?? 0)
        commandField.stringValue = settings.command
        serverField.stringValue = settings.server
    }

    /// Only the field of the chosen way can be typed in; the hint follows what is typed.
    private func refresh() {
        let settings = shown
        commandField.isEnabled = settings.mode == .command
        serverField.isEnabled = settings.mode == .server
        hint.stringValue = settings.hint(path: ProcessInfo.processInfo.environment["PATH"]) {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    @objc private func apply(_ sender: Any?) {
        refresh()
        Self.save(shown)
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }
    func controlTextDidEndEditing(_ obj: Notification) { apply(nil) }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        apply(nil)
    }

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
