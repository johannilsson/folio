import AppKit
import FolioKit

/// What the app was started with, shared by every window.
enum AppConfig {
    /// The built frontend (the diagram page). Inside the .app it is bundled; from `swift run` it is the
    /// checkout this was compiled from.
    static var dist: URL = {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("dist"),
            FileManager.default.fileExists(atPath: bundled.appendingPathComponent("diagram.html").path)
        {
            return bundled
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("frontend/dist")
    }()
    static var selfTest = false
    /// `--only <areas>` with `--self-test`: the comma-separated `SelfTest.Area` names to run. Nil runs all.
    static var selfTestOnly: String?
    /// How PlantUML diagrams are drawn (Settings ▸ Diagrams), kept in the defaults: `PlantUML` (off, command
    /// or server), `PlantUMLCommand` and `PlantUMLServer`. `-PlantUMLCommand …` on the command line works too.
    static var plantuml: PlantUMLSettings {
        get {
            let defaults = UserDefaults.standard
            return PlantUMLSettings(
                mode: defaults.string(forKey: "PlantUML"),
                command: defaults.string(forKey: "PlantUMLCommand"),
                server: defaults.string(forKey: "PlantUMLServer")
            )
        }
        // Only what is needed is kept, so a mode the other two already imply is not, and `defaults write`
        // of a command or server still works for a reader who never chose one here.
        set {
            let defaults = UserDefaults.standard
            func keep(_ value: String?, _ key: String) {
                if let value, !value.isEmpty {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
            let implied = PlantUMLSettings(mode: nil, command: newValue.command, server: newValue.server).mode
            keep(newValue.mode == implied ? nil : newValue.mode.rawValue, "PlantUML")
            keep(newValue.command, "PlantUMLCommand")
            keep(newValue.server, "PlantUMLServer")
        }
    }
    static var renderPlantUML: Bool { plantuml.renderer != nil }
    /// With the comments pane closed, every card sits in the text under its row (View ▸ Comments Inline, or Settings ▸
    /// General) rather than only the focused one floating beside it. One choice for every window, kept across launches.
    static var commentsInline: Bool {
        get { UserDefaults.standard.bool(forKey: "CommentsInline") }
        set { UserDefaults.standard.set(newValue, forKey: "CommentsInline") }
    }
    /// The colours of the text, cards, diagrams and code (Folio ▸ Settings…), kept in the defaults as `Theme`:
    /// one for every window, kept across launches. `-Theme sepia` on the command line works too.
    static var theme: Theme {
        get { Theme.named(UserDefaults.standard.string(forKey: "Theme")) }
        set { UserDefaults.standard.set(newValue.id, forKey: "Theme") }
    }
    /// How large the document's text is drawn (View ▸ Bigger Text…), kept in the defaults as `TextZoom`:
    /// one for every window, kept across launches. Always one of `TextZoom.levels`.
    static var textZoom: CGFloat {
        get { TextZoom.level(CGFloat(UserDefaults.standard.double(forKey: "TextZoom"))) }
        set { UserDefaults.standard.set(Double(TextZoom.level(newValue)), forKey: "TextZoom") }
    }
    /// `shade` of the theme, for the look it is drawn in, and of the new theme when drawn again after it changes.
    static func color(_ shade: KeyPath<Theme, Theme.Shade>) -> NSColor { Theme.color(shade) { Self.theme } }
    /// `--set <name>`, `--screenshot <png>` and `--appearance light|dark`: see Screenshot.swift.
    static var openSet: String?
    static var screenshot: String?
    static var appearance: String?
}

/// One open markdown file. The source editor saves its own edits, so this
/// never has unsaved changes of its own and has no Save: AppKit supplies the window,
/// the title and proxy icon, Open Recent, and opening from Finder.
final class FolioDocument: NSDocument {
    private(set) var files: Document!

    override static var autosavesInPlace: Bool { false }

    // Undo belongs to the editors: the source's text view and the annotation actions. With a document
    // undo manager the window would answer Edit > Undo itself and they would never get it.
    override init() {
        super.init()
        hasUndoManager = false
    }

    override func read(from url: URL, ofType typeName: String) throws {
        files = try Document(file: url.standardizedFileURL)
    }

    override func makeWindowControllers() {
        if let url = fileURL { RecentFiles.note(url) }
        addWindowController(FolioWindowController(document: self))
    }

    /// The file name as it is on disk, extension included.
    override var displayName: String! {
        get { fileURL?.lastPathComponent ?? super.displayName }
        set { super.displayName = newValue }
    }

    override func close() {
        files?.stopWatching()
        super.close()
    }
}
