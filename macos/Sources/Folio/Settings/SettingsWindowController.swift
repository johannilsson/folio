import AppKit
import FolioKit

/// Folio ▸ Settings… (⌘,): every setting of the app in one window, one tab per topic, picked in its toolbar.
/// - General: the theme, and whether comments sit in the text when the comments pane is closed (`GeneralSettingsPane`).
/// - Diagrams: how PlantUML blocks are drawn (`DiagramSettingsPane`).
/// - Agents: letting MCP clients in, connecting them, and the agent skill (`AgentSettingsPane`).
///
/// Each tab reads what is kept when it is shown and keeps a change as it is made: there is no Apply.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    enum Tab: String, CaseIterable {
        case general, diagrams, agents

        var title: String {
            switch self {
            case .general: "General"
            case .diagrams: "Diagrams"
            case .agents: "Agents"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .diagrams: "chart.bar.doc.horizontal"
            case .agents: "sparkles"
            }
        }
    }

    /// The width of every tab, so the window only grows and shrinks in height between them.
    static let width: CGFloat = 560

    let general = GeneralSettingsPane()
    let diagrams = DiagramSettingsPane()
    let agents: AgentSettingsPane
    private(set) var tab: Tab = .general

    /// `installSkill` installs the agent skill and says where it went (`AppDelegate.installSkill()`).
    init(installSkill: @escaping @MainActor () throws -> SkillStatus) {
        agents = AgentSettingsPane(installSkill: installSkill)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.toolbarStyle = .preference
        super.init(window: window)
        window.delegate = self
        let toolbar = NSToolbar(identifier: "settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        select(.general)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Brings the window forward on `tab`, or on the tab last shown, with the settings as they are kept.
    func show(_ tab: Tab? = nil) {
        select(tab ?? self.tab)
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
    }

    /// Shows `tab`'s settings as they are kept; the window fits them, keeping its top edge where it is.
    func select(_ tab: Tab) {
        guard let window else { return }
        // What is typed in a field of the tab being left is kept first.
        window.makeFirstResponder(nil)
        self.tab = tab
        let pane: NSViewController
        switch tab {
        case .general:
            general.refresh()
            pane = general
        case .diagrams:
            diagrams.refresh()
            pane = diagrams
        case .agents:
            agents.refresh()
            pane = agents
        }
        window.toolbar?.selectedItemIdentifier = NSToolbarItem.Identifier(tab.rawValue)
        window.title = tab.title
        let view = pane.view
        let size = NSSize(width: Self.width, height: view.fittingSize.height)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.contentView = view
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    @objc private func pick(_ sender: NSToolbarItem) {
        if let tab = Tab(rawValue: sender.itemIdentifier.rawValue) { select(tab) }
    }

    func windowWillClose(_ notification: Notification) {
        // Leaving a field keeps what was typed in it (the Diagrams tab's command and server).
        window?.makeFirstResponder(nil)
    }

    /// Keeps `theme` and draws every window again in it: its colours are taken when a view is drawn,
    /// and each preview draws its diagrams again.
    static func apply(theme: Theme) {
        guard theme != AppConfig.theme else { return }
        AppConfig.theme = theme
        func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }
        for window in NSApp.windows {
            // From the frame view, so the window's own background (behind the text) is drawn again too.
            if let frame = window.contentView?.superview ?? window.contentView { redraw(frame) }
            guard let editor = window.windowController as? EditorWindowController else { continue }
            // A new colour, so the window does not keep the one it resolved before.
            window.backgroundColor = AppConfig.color(\.background)
            editor.scrollHost.preview.themeChanged()
            editor.scrollHost.source.themeChanged()
        }
    }

    // MARK: NSToolbarDelegate

    private var tabIDs: [NSToolbarItem.Identifier] { Tab.allCases.map { NSToolbarItem.Identifier($0.rawValue) } }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tabIDs }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tabIDs }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tabIDs }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = Tab(rawValue: id.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(pick(_:))
        return item
    }
}

/// The parts every tab is made of: a grid of right-aligned labels and their controls, with grey notes under them.
@MainActor
enum SettingsLayout {
    /// The width of the controls column.
    static let controlsWidth: CGFloat = 380

    static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        return label
    }

    /// A grey line under a control that says what it does.
    static func note(_ text: String = "") -> NSTextField {
        let note = NSTextField(wrappingLabelWithString: text)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = controlsWidth
        return note
    }

    static func grid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.column(at: 1).width = controlsWidth
        return grid
    }

    /// A line across both columns, between the sections of a tab.
    static func separatorRow(in grid: NSGridView, at index: Int) {
        let line = NSBox()
        line.boxType = .separator
        grid.insertRow(at: index, with: [line, NSGridCell.emptyContentView])
        let row = grid.row(at: index)
        row.mergeCells(in: NSRange(location: 0, length: 2))
        row.cell(at: 0).xPlacement = .fill
        row.topPadding = 6
        row.bottomPadding = 6
        row.yPlacement = .center
    }

    /// The tab's view: the grid, with the window's margins around it.
    static func page(_ grid: NSGridView) -> NSView {
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: SettingsWindowController.width),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        return content
    }
}
