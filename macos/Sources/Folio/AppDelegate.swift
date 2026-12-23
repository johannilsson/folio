import AppKit
import FolioKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Files named on the command line (`Folio notes.md`); Finder and `open` go through AppKit.
    let initialFiles: [URL]

    init(initialFiles: [URL]) {
        self.initialFiles = initialFiles
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard FileManager.default.fileExists(atPath: AppConfig.dist.appendingPathComponent("diagram.html").path) else {
            fputs("no diagram.html in \(AppConfig.dist.path); run `pnpm build` in frontend/\n", stderr)
            exit(66)
        }
        // From `swift run` there is no bundle to hold the icon; use the one in the checkout.
        if Bundle.main.url(forResource: "AppIcon", withExtension: "icns") == nil {
            let checkoutIcon = AppConfig.dist.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("macos/Resources/AppIcon.icns")
            if let icon = NSImage(contentsOf: checkoutIcon) { NSApp.applicationIconImage = icon }
        }
        NSApp.mainMenu = buildMenu()
        NSApp.activate(ignoringOtherApps: true)
        watchWindowsForWelcome()

        switch AppConfig.appearance {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }

        // Claude's MCP server asks this app what the reader has open, once the person has allowed MCP clients
        // (Settings ▸ Agents). The self-test starts it on a socket of its own.
        if !AppConfig.selfTest, Rust.mcpAllowed { MainActor.assumeIsolated { _ = AppServer.start() } }

        if AppConfig.selfTest {
            runSelfTest()
        } else if let name = AppConfig.openSet {
            let window = openSet(name)
            if let path = AppConfig.screenshot, let window {
                Task { @MainActor in
                    await Screenshot.run(window, to: path)
                    exit(0)
                }
            }
        } else {
            for url in initialFiles { open(url) }
        }
    }

    func open(_ url: URL, completion: ((FolioDocument?) -> Void)? = nil) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
            if let error { NSApp.presentError(error) }
            completion?(document as? FolioDocument)
        }
    }

    // MARK: sets

    static let markdownTypes: [UTType] = [UTType("net.daringfireball.markdown"), UTType(filenameExtension: "md")]
        .compactMap { $0 }

    /// The open set windows by set name, so opening a set again brings its window forward.
    private var setWindows: [String: SetWindowController] = [:]

    /// Opens the set in a window, or brings its window forward. A set with no files yet asks
    /// for some first, since the window needs a file to open on.
    @discardableResult
    func openSet(_ name: String) -> SetWindowController? {
        if let existing = setWindows[name] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        do {
            var info = try Rust.setLoad(name)
            if info.allFiles.isEmpty {
                guard let files = chooseMarkdownFiles(message: "“\(name)” has no files yet. Choose some to add."),
                    !files.isEmpty
                else {
                    return nil
                }
                try Rust.setAdd(name, files: files)
                info = try Rust.setLoad(name)
            }
            let controller = SetWindowController(set: info)
            setWindows[name] = controller
            controller.onClose = { [weak self] in self?.setWindows[name] = nil }
            controller.showWindow(nil)
            return controller
        } catch {
            NSApp.presentError(error)
            return nil
        }
    }

    /// File > New Set…: a name, then the files to start with.
    @objc func newSet(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "New Set"
        alert.informativeText =
            "A set groups markdown files, from any folders, in one window. Name it with letters, digits, “-”, “_” and “.”."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "checkout-redesign"
        alert.accessoryView = field
        alert.addButton(withTitle: "Choose Files…")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard let files = chooseMarkdownFiles(message: "Choose the markdown files for “\(name)”"), !files.isEmpty else {
            return
        }
        do {
            try Rust.setAdd(name, files: files)
            openSet(name)
        } catch {
            NSApp.presentError(error)
        }
    }

    private func chooseMarkdownFiles(message: String) -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.markdownTypes
        panel.message = message
        return panel.runModal() == .OK ? panel.urls : nil
    }

    @objc private func openSetFromMenu(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { openSet(name) }
    }

    // `folio open --set <name>` arrives as folio://set/<name>, `folio link` URLs as
    // folio://annotation/<id>?… or folio://passage?…; files as file URLs, which the document controller handles.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme == "folio", url.host == "set" {
                openSet(url.lastPathComponent)
            } else if url.scheme == "folio", url.host == "annotation" || url.host == "passage" {
                openLink(url)
            } else if url.isFileURL {
                open(url)
            }
        }
    }

    /// Opens the file a folio://annotation or folio://passage link names and brings its annotation or text
    /// into view (`AppServer.open`). A link to an annotation that is resolved, or gone, just opens the file.
    func openLink(_ url: URL) {
        guard let link = FolioLink(url) else { return }
        // Same as the MCP `reveal`: a file that a set window has opens there, not in a window of its own.
        MainActor.assumeIsolated { AppServer.open(link) }
    }

    // MARK: launching without a file

    private(set) lazy var welcome = WelcomeWindowController(app: self)

    private func watchWindowsForWelcome() {
        // Both are watched for as long as the app runs, so there is no observer to keep and remove.
        // swiftlint:disable discarded_notification_center_observer
        let center = NotificationCenter.default
        // A document or set window coming forward puts the welcome window away.
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            // A commit made elsewhere while the window was behind: the change marks compare with it.
            MainActor.assumeIsolated {
                (note.object as? NSWindow).flatMap { $0.windowController as? EditorWindowController }?
                    .refreshCommitted()
            }
            guard (note.object as? NSWindow)?.windowController is EditorWindowController,
                self?.welcome.window?.isVisible == true
            else { return }
            self?.welcome.close()
        }
        // Closing the last one brings it back, in the same turn so the app is never without a
        // window: it quits only when the welcome window itself is closed.
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let closing = note.object as? NSWindow, closing.windowController is EditorWindowController else {
                return
            }
            let others = NSApp.windows.contains {
                $0 !== closing && $0.windowController is EditorWindowController && ($0.isVisible || $0.isMiniaturized)
            }
            if !others { self?.showWelcome(nil) }
        }
        // swiftlint:enable discarded_notification_center_observer
    }

    // The app delegate lives as long as the app.
    // swiftlint:disable:next unowned_variable_capture
    @MainActor private(set) lazy var settings = SettingsWindowController(installSkill: { [unowned self] in
        try installSkill()
    })

    /// Folio ▸ Settings…: every setting of the app, in one window.
    @MainActor @objc func showSettings(_ sender: Any?) { settings.show() }

    /// Window ▸ Welcome to Folio, and what launching with nothing to open shows.
    @objc func showWelcome(_ sender: Any?) { welcome.show() }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        initialFiles.isEmpty && !AppConfig.selfTest && AppConfig.openSet == nil
    }

    /// Nothing to show yet: the welcome window, at launch and when the Dock icon is clicked.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        showWelcome(nil)
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome(nil) }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppServer.stop() }
    }

    // MARK: agent skill

    /// Settings ▸ Agents and the welcome card's pill: puts the skill this version ships into the skills folder of
    /// each agent found. The card stays, reading Installed, until the window is next shown.
    @MainActor func installSkill() throws -> SkillStatus {
        let status = try Rust.installSkill()
        welcome.showSkill(status, keep: true)
        return status
    }

    /// The welcome card's pill.
    @MainActor @objc func installSkill(_ sender: Any?) {
        do {
            _ = try installSkill()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Folio could not install the skill"
            alert.informativeText = (error as? RustError)?.description ?? error.localizedDescription
            alert.runModal()
        }
    }

    // MARK: self-test

    private func runSelfTest() {
        Task { @MainActor in
            let only = AppConfig.selfTestOnly.map {
                Set($0.split(separator: ",").compactMap { SelfTest.Area(rawValue: String($0)) })
            }
            let ok = await SelfTest(app: self, source: initialFiles[0], only: only).run()
            exit(ok ? 0 : 1)
        }
    }

    @MainActor func openForSelfTest(_ url: URL) async -> FolioWindowController? {
        let document = await withCheckedContinuation { continuation in
            open(url) { continuation.resume(returning: $0) }
        }
        return document?.windowControllers.first as? FolioWindowController
    }

    var openSetCount: Int { setWindows.count }

    // MARK: menus

    // MARK: undo

    /// In the source, Undo goes back through the text view's history, which has the annotation
    /// actions in it. In the preview it takes back the last annotation action (a rejected
    /// suggestion, a reply). A text field of the annotation UI keeps its own undo.
    @MainActor @objc private func undoEdit(_ sender: Any?) {
        let responder = frontWindow?.firstResponder
        if frontEditor?.annotations.undo(from: responder) == true { return }
        responder?.tryToPerform(Selector(("undo:")), with: sender)
    }

    @MainActor @objc private func redoEdit(_ sender: Any?) {
        let responder = frontWindow?.firstResponder
        if frontEditor?.annotations.redo(from: responder) == true { return }
        responder?.tryToPerform(Selector(("redo:")), with: sender)
    }

    /// Undo and Redo are greyed out when there is nothing to undo.
    @MainActor func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let responder = frontWindow?.firstResponder
        switch item.action {
        case #selector(undoEdit(_:)):
            return frontEditor?.annotations.canUndo(from: responder) ?? responder?.undoManager?.canUndo ?? false
        case #selector(redoEdit(_:)):
            return frontEditor?.annotations.canRedo(from: responder) ?? responder?.undoManager?.canRedo ?? false
        default: return true
        }
    }

    @MainActor private var frontEditor: EditorWindowController? {
        frontWindow?.windowController as? EditorWindowController
    }

    /// The window Undo is for: the key window, or the front editor window if the app is not active.
    @MainActor private var frontWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.orderedWindows.first { $0.windowController is EditorWindowController }
    }

    /// File ▸ Open Recent ▸ Clear Menu: the list in `recents.json`, AppKit's (the Dock menu) and the welcome window's.
    @objc private func clearRecents(_ sender: Any?) {
        welcome.clearRecents()
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        open(url)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == "Open Set" {
            let names = (try? Rust.setNames()) ?? []
            for name in names {
                let item = NSMenuItem(title: name, action: #selector(openSetFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
                menu.addItem(item)
            }
            if names.isEmpty {
                let none = NSMenuItem(title: "No Sets", action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            return
        }
        let urls = RecentFiles.list()
        for url in urls {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecents(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !urls.isEmpty
        menu.addItem(clear)
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        let window = windowMenu()
        for menu in [folioMenu(), fileMenu(), editMenu(), viewMenu(), goMenu(), window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        NSApp.windowsMenu = window
        return main
    }

    private func folioMenu() -> NSMenu {
        let menu = NSMenu(title: "Folio")
        menu.addItem(
            withTitle: "About Folio",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        menu.addItem(.separator())
        // Every setting, MCP clients and the agent skill included, is in the one Settings window.
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide Folio", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = menu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        others.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(
            withTitle: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Folio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.delegate = self
        recent.submenu = recentMenu
        menu.addItem(recent)
        // The command palette: a file, an annotation or a command by a few of its letters.
        menu.addItem(
            withTitle: "Open Quickly…",
            action: #selector(EditorWindowController.showPalette(_:)),
            keyEquivalent: "p"
        )
        menu.addItem(.separator())

        // Sets: these two act on the app, the group after them on the set window in front.
        let new = menu.addItem(withTitle: "New Set…", action: #selector(newSet(_:)), keyEquivalent: "n")
        new.keyEquivalentModifierMask = [.command, .shift]
        new.target = self
        let sets = NSMenuItem(title: "Open Set", action: nil, keyEquivalent: "")
        let setsMenu = NSMenu(title: "Open Set")
        setsMenu.delegate = self
        sets.submenu = setsMenu
        menu.addItem(sets)
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Add Files to Set…",
            action: #selector(SetWindowController.addFilesToSet(_:)),
            keyEquivalent: ""
        )
        menu.addItem(
            withTitle: "Remove from Set",
            action: #selector(SetWindowController.removeFromSet(_:)),
            keyEquivalent: ""
        )
        menu.addItem(withTitle: "Delete Set…", action: #selector(SetWindowController.deleteSet(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }

    /// Cut/copy/paste have no target, so they reach the first responder. Undo and Redo first ask the
    /// window's annotation actions.
    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: #selector(undoEdit(_:)), keyEquivalent: "z").target = self
        let redo = menu.addItem(withTitle: "Redo", action: #selector(redoEdit(_:)), keyEquivalent: "z")
        redo.target = self
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Find…", action: #selector(EditorWindowController.showFind(_:)), keyEquivalent: "f")
        menu.addItem(withTitle: "Find Next", action: #selector(EditorWindowController.findNext(_:)), keyEquivalent: "g")
        let previous = menu.addItem(
            withTitle: "Find Previous",
            action: #selector(EditorWindowController.findPrevious(_:)),
            keyEquivalent: "g"
        )
        previous.keyEquivalentModifierMask = [.command, .shift]
        return menu
    }

    /// The panes' items say what they do, Show or Hide, by the window in front (`MenuTitles`).
    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        // Only set windows have a sidebar, so this is dimmed in the others. The split view names it Show or Hide.
        let sidebar = menu.addItem(
            withTitle: "Show Sidebar",
            action: #selector(NSSplitViewController.toggleSidebar(_:)),
            keyEquivalent: "s"
        )
        sidebar.keyEquivalentModifierMask = [.command, .control]
        let source = menu.addItem(
            withTitle: MenuTitles.mode(sourceOn: false),
            action: #selector(FolioWindowController.toggleSource(_:)),
            keyEquivalent: "p"
        )
        source.keyEquivalentModifierMask = [.command, .shift]
        // Only set windows have the Open pane, so this is dimmed in the others.
        let open = menu.addItem(
            withTitle: MenuTitles.pane("Open Items", shown: false),
            action: #selector(SetWindowController.toggleOpenPane(_:)),
            keyEquivalent: "o"
        )
        open.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        let comments = menu.addItem(
            withTitle: MenuTitles.pane("Comments", shown: false),
            action: #selector(FolioWindowController.toggleComments(_:)),
            keyEquivalent: "m"
        )
        comments.keyEquivalentModifierMask = [.command, .shift]
        let inline = menu.addItem(
            withTitle: "Comments Inline",
            action: #selector(EditorWindowController.toggleCommentsInline(_:)),
            keyEquivalent: "i"
        )
        inline.keyEquivalentModifierMask = [.command, .option]
        // Every change since the last commit open in place at once, or all shut again.
        // ⇧⌘D: ⌥⌘D is the system's Show Dock.
        let allChanges = menu.addItem(
            withTitle: "Show All Changes",
            action: #selector(EditorWindowController.toggleAllChanges(_:)),
            keyEquivalent: "d"
        )
        allChanges.keyEquivalentModifierMask = [.command, .shift]
        // Xcode's keys for folding code: ⌥⌘← and ⌥⌘→. Holding ⇧ turns each into its All form, as in Xcode.
        let left = functionKey(NSLeftArrowFunctionKey)
        let right = functionKey(NSRightArrowFunctionKey)
        for (title, action, key, all) in [
            ("Collapse Comment", #selector(EditorWindowController.collapseComment(_:)), left, false),
            ("Collapse All Comments", #selector(EditorWindowController.collapseAllComments(_:)), left, true),
            ("Expand Comment", #selector(EditorWindowController.expandComment(_:)), right, false),
            ("Expand All Comments", #selector(EditorWindowController.expandAllComments(_:)), right, true),
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = all ? [.command, .option, .shift] : [.command, .option]
            item.isAlternate = all
        }
        menu.addItem(.separator())
        // The text's size, with the keys of Safari and TextEdit. ⌘= is ⌘+ without ⇧, so it works too, unseen.
        menu.addItem(
            withTitle: "Actual Size",
            action: #selector(EditorWindowController.actualSizeText(_:)),
            keyEquivalent: "0"
        )
        menu.addItem(
            withTitle: "Bigger Text",
            action: #selector(EditorWindowController.biggerText(_:)),
            keyEquivalent: "+"
        )
        let equals = menu.addItem(
            withTitle: "Bigger Text",
            action: #selector(EditorWindowController.biggerText(_:)),
            keyEquivalent: "="
        )
        equals.isHidden = true
        equals.allowsKeyEquivalentWhenHidden = true
        menu.addItem(
            withTitle: "Smaller Text",
            action: #selector(EditorWindowController.smallerText(_:)),
            keyEquivalent: "-"
        )
        menu.addItem(.separator())
        let full = menu.addItem(
            withTitle: "Enter Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        full.keyEquivalentModifierMask = [.command, .control]
        return menu
    }

    /// Only set windows go back and forward, so these are dimmed in the others. Safari's and Xcode's keys.
    private func goMenu() -> NSMenu {
        let menu = NSMenu(title: "Go")
        menu.addItem(withTitle: "Back", action: #selector(SetWindowController.goBack(_:)), keyEquivalent: "[")
        menu.addItem(withTitle: "Forward", action: #selector(SetWindowController.goForward(_:)), keyEquivalent: "]")
        // What changed since the last commit, in the source and in the preview.
        menu.addItem(.separator())
        let down = functionKey(NSDownArrowFunctionKey)
        let up = functionKey(NSUpArrowFunctionKey)
        let next = menu.addItem(
            withTitle: "Next Change",
            action: #selector(EditorWindowController.nextChange(_:)),
            keyEquivalent: down
        )
        next.keyEquivalentModifierMask = [.option, .command]
        let previous = menu.addItem(
            withTitle: "Previous Change",
            action: #selector(EditorWindowController.previousChange(_:)),
            keyEquivalent: up
        )
        previous.keyEquivalentModifierMask = [.option, .command]
        // Opens the change at the caret in place, or closes it; beside the keys that go from change to change.
        let toggle = menu.addItem(
            withTitle: "Toggle Change",
            action: #selector(EditorWindowController.toggleChange(_:)),
            keyEquivalent: "\r"
        )
        toggle.keyEquivalentModifierMask = [.option, .command]
        // What the card's buttons do, without opening it. Revert has no key: it is chosen on purpose.
        let keep = menu.addItem(
            withTitle: "Keep Change",
            action: #selector(EditorWindowController.keepChange(_:)),
            keyEquivalent: "k"
        )
        keep.keyEquivalentModifierMask = [.option, .command]
        menu.addItem(
            withTitle: "Revert Change",
            action: #selector(EditorWindowController.revertChange(_:)),
            keyEquivalent: ""
        )
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Go to Line…",
            action: #selector(EditorWindowController.goToLine(_:)),
            keyEquivalent: "l"
        )
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        let welcome = menu.addItem(
            withTitle: "Welcome to Folio",
            action: #selector(showWelcome(_:)),
            keyEquivalent: "1"
        )
        welcome.keyEquivalentModifierMask = [.command, .shift]
        welcome.target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Bring All to Front",
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )
        return menu
    }

    /// The key equivalent of a key AppKit has a number for, such as `NSLeftArrowFunctionKey`.
    private func functionKey(_ key: Int) -> String { String(utf16CodeUnits: [unichar(key)], count: 1) }
}
