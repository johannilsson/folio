import AppKit
import FolioKit

/// Settings ▸ Agents: everything that lets an agent work with Folio, top to bottom.
/// - **Allow MCP Clients**: MCP clients read and annotate documents only while it is on, and it is off until
///   the person turns it on (`AppServer.allow`).
/// - **Connect**: the MCP server is the app's own binary, so a tool needs to be told its path. A pop-up picks the
///   tool and shows what to run or paste for it (`Rust.mcpSnippets`); Copy puts the shown text on the pasteboard.
///   For a tool whose config Folio can write (Claude Desktop, Codex), Add for Me writes the same entry into that
///   file, which the line under it names, and says what it did. It waits for Allow MCP Clients.
/// - **Agent skill**: installs the skill this version ships, updates it, or puts it back
///   (`AppDelegate.installSkill()`).
@MainActor
final class AgentSettingsPane: NSViewController {
    private let installSkill: @MainActor () throws -> SkillStatus
    /// What each tool needs; empty, with `snippetsError` said in the hint, if Folio could not prepare it.
    private var snippets: [Rust.Snippet] = []
    private var snippetsError: String?

    private let allowBox = NSButton(checkboxWithTitle: "Allow MCP Clients", target: nil, action: nil)
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let hint = SettingsLayout.note()
    private let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: SettingsLayout.controlsWidth, height: 120))
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let addButton = NSButton(title: "Add for Me", target: nil, action: nil)
    private let status = SettingsLayout.note()
    private let skillButton = NSButton(title: "Install", target: nil, action: nil)
    private let skillLine = SettingsLayout.note()

    init(installSkill: @escaping @MainActor () throws -> SkillStatus) {
        self.installSkill = installSkill
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        allowBox.target = self
        allowBox.action = #selector(toggleAllowed(_:))

        popup.target = self
        popup.action = #selector(pick(_:))

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 120).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: SettingsLayout.controlsWidth).isActive = true
        textView.isEditable = false
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(
            width: SettingsLayout.controlsWidth,
            height: .greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView

        copyButton.target = self
        copyButton.action = #selector(copySnippet(_:))
        addButton.target = self
        addButton.action = #selector(add(_:))
        let buttons = NSStackView(views: [copyButton, addButton])
        buttons.spacing = 8

        skillButton.target = self
        skillButton.action = #selector(install(_:))

        let grid = SettingsLayout.grid([
            [SettingsLayout.label("MCP:"), allowBox],
            [
                NSGridCell.emptyContentView,
                SettingsLayout.note(
                    "Lets MCP clients such as Claude Code, Claude Desktop and Codex read and annotate your documents. "
                        + "Off until you turn it on; you can turn it off again at any time."
                ),
            ],
            [SettingsLayout.label("Connect:"), popup],
            [NSGridCell.emptyContentView, hint],
            [NSGridCell.emptyContentView, scroll],
            [NSGridCell.emptyContentView, buttons],
            [NSGridCell.emptyContentView, status],
            [SettingsLayout.label("Agent skill:"), skillButton],
            [NSGridCell.emptyContentView, skillLine],
        ])
        grid.row(at: 4).yPlacement = .top
        SettingsLayout.separatorRow(in: grid, at: 7)
        view = SettingsLayout.page(grid)
    }

    /// The tab, as things are now: what each tool needs (with this app's path, wherever it is now), whether
    /// clients are allowed, and the skill's state. The tool picked stays picked.
    func refresh() {
        _ = view
        let picked = max(0, popup.indexOfSelectedItem)
        do {
            snippets = try AppServer.clientSnippets()
            snippetsError = nil
        } catch {
            snippets = []
            snippetsError = (error as? RustError)?.description ?? error.localizedDescription
        }
        popup.removeAllItems()
        popup.addItems(withTitles: snippets.map(\.name))
        popup.isEnabled = !snippets.isEmpty
        select(snippets.indices.contains(picked) ? picked : 0)
        syncAllowed()
        if let skill = try? Rust.skillStatus() {
            skillButton.title = skill.actionTitle
            skillLine.stringValue = skill.pitch
        }
    }

    /// What is shown for the selected tool.
    var shownText: String { textView.string }
    /// The line under Copy and Add for Me: which file Add for Me writes, then what was done.
    var statusText: String { status.stringValue }
    /// Whether the selected tool has Add for Me.
    var canAdd: Bool { !addButton.isHidden }
    /// Whether Add for Me can be pressed: only while MCP clients are allowed.
    var addEnabled: Bool { addButton.isEnabled }
    /// The Allow box, as it is shown.
    var allowShown: Bool { allowBox.state == .on }

    /// Ticks or unticks the Allow box, as a click does.
    func setAllowed(_ on: Bool) {
        _ = view
        allowBox.state = on ? .on : .off
        toggleAllowed(nil)
    }

    @objc private func toggleAllowed(_ sender: Any?) {
        do {
            try AppServer.allow(allowBox.state == .on)
        } catch {
            status.stringValue = (error as? RustError)?.description ?? error.localizedDescription
            status.textColor = .systemRed
        }
        syncAllowed()
    }

    private func syncAllowed() {
        allowBox.state = Rust.mcpAllowed ? .on : .off
        addButton.isEnabled = Rust.mcpAllowed
    }

    func select(_ index: Int) {
        _ = view
        popup.selectItem(at: index)
        show(index)
    }

    @objc private func pick(_ sender: Any?) {
        show(popup.indexOfSelectedItem)
    }

    private func show(_ index: Int) {
        guard snippets.indices.contains(index) else {
            hint.stringValue = snippetsError.map { "Folio could not prepare the settings: \($0)" } ?? ""
            textView.string = ""
            copyButton.isEnabled = false
            addButton.isHidden = true
            status.stringValue = ""
            return
        }
        let snippet = snippets[index]
        hint.stringValue = snippet.hint
        textView.string = snippet.text
        copyButton.isEnabled = true
        addButton.isHidden = snippet.client == nil
        addButton.isEnabled = Rust.mcpAllowed
        status.textColor = .secondaryLabelColor
        status.stringValue =
            snippet.client == nil
            ? ""
            : "Add for Me writes this into \(snippet.config ?? "its config"), keeping everything else in the file."
    }

    @objc private func copySnippet(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(shownText, forType: .string)
        status.textColor = .secondaryLabelColor
        status.stringValue = "Copied."
    }

    /// Add for Me: writes the selected tool's entry into its config.
    @objc func add(_ sender: Any?) {
        guard snippets.indices.contains(popup.indexOfSelectedItem) else { return }
        let snippet = snippets[popup.indexOfSelectedItem]
        guard let client = snippet.client else { return }
        do {
            let result = try AppServer.connect(client: client)
            switch result.change {
            case .unchanged: status.stringValue = "Already in \(result.config); nothing changed."
            case .added: status.stringValue = "Added to \(result.config). Restart \(snippet.name) to use it."
            case .updated: status.stringValue = "Updated in \(result.config). Restart \(snippet.name) to use it."
            }
            status.textColor = .labelColor
        } catch {
            status.stringValue = (error as? RustError)?.description ?? error.localizedDescription
            status.textColor = .systemRed
        }
    }

    /// Install, Update or Reinstall: puts the skill in place and says where.
    @objc func install(_ sender: Any?) {
        do {
            let skill = try installSkill()
            skillButton.title = skill.actionTitle
            skillLine.stringValue =
                "Installed for \(skill.agents):\n"
                + skill.places.map { ($0.file as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
                + "\nStart a new session in the agent to pick it up."
        } catch {
            skillLine.stringValue =
                "Folio could not install the skill: "
                + ((error as? RustError)?.description ?? error.localizedDescription)
        }
    }
}
