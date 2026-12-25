import AppKit
import FolioKit

/// The command palette (File ▸ Open Quickly…, ⌘P, and Go ▸ Go to Line…, ⌘L): a panel over the top of the
/// editor with one field and the rows that match it. What the field means and which rows it shows is
/// `Palette` in FolioKit; the window gathers the items and does what a chosen row says (`onChoose`, `onLine`).
/// The keyboard stays in the field: ↑ and ↓ choose a row, Return runs it, Esc or a click elsewhere closes.
@MainActor
final class PalettePanel: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate
{
    /// A borderless panel that can take the keyboard.
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private static let width: CGFloat = 520
    private static let rowHeight: CGFloat = 30
    private static let shownRows = 8
    private static let fieldArea: CGFloat = 44

    private let panel = KeyPanel(
        contentRect: NSRect(x: 0, y: 0, width: PalettePanel.width, height: PalettePanel.fieldArea),
        styleMask: [.borderless],
        backing: .buffered,
        defer: true
    )
    let field = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private weak var parent: NSWindow?

    private var items: [Palette.Item] = []
    private(set) var rows: [Palette.Row] = []
    /// What a line query says instead of rows, and the line it goes to.
    private var line: Palette.LineRow?
    private var lines = 1

    /// A row was chosen; the panel has closed.
    var onChoose: (Palette.Item) -> Void = { _ in }
    /// A line was chosen; the panel has closed.
    var onLine: (Int) -> Void = { _ in }

    var isOpen: Bool { panel.isVisible }
    /// Whether the keyboard is in the field, for the self-test.
    var fieldHasKeyboard: Bool {
        panel.isKeyWindow && field.currentEditor() != nil && panel.firstResponder === field.currentEditor()
    }

    override init() {
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.hidesOnDeactivate = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        panel.contentView = background

        field.placeholderString = "Files, annotations and commands · > commands · : line"
        field.font = .systemFont(ofSize: 15)
        field.focusRingType = .none
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Open Quickly")
        background.addSubview(field)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.setAccessibilityLabel("Results")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        background.addSubview(scroll)
    }

    // MARK: opening and closing

    /// Opens over `parent`, its top middle at `top` (on screen), with `items` to find in, a text of `lines`
    /// lines to go to, and `text` already typed (":" for Go to Line).
    func show(in parent: NSWindow, top: NSPoint, width: CGFloat, items: [Palette.Item], lines: Int, text: String) {
        self.parent = parent
        self.items = items
        self.lines = lines
        let wide = min(Self.width, max(240, width - 40))
        panel.setFrame(
            NSRect(x: top.x - wide / 2, y: top.y - Self.fieldArea, width: wide, height: Self.fieldArea),
            display: false
        )
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        field.stringValue = text
        refresh()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        // The caret after what is typed, not all of it selected.
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
    }

    /// Closes the panel. `refocus`: the window it is over gets the keyboard back; not after a click in
    /// another window, which has it then.
    func close(refocus: Bool = true) {
        guard panel.isVisible else { return }
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if refocus { parent?.makeKeyAndOrderFront(nil) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // A click elsewhere: in the window under the panel, that window has the keyboard by now.
        close(refocus: false)
    }

    // MARK: the field

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        perform(selector)
    }

    /// What the field's keys do: the arrows choose, Return runs, Esc closes. Returns whether the key was used.
    @discardableResult
    func perform(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            move(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            move(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            choose(table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    /// Types `text` into the field, as the self-test does.
    func type(_ text: String) {
        field.stringValue = text
        refresh()
    }

    /// The titles of the rows shown, for the self-test.
    var shownTitles: [String] { line.map { [$0.title] } ?? rows.map(\.item.title) }

    private func move(by step: Int) {
        let count = numberOfRows(in: table)
        guard count > 0, line == nil, !rows.isEmpty else { return }
        let next = min(max(table.selectedRow + step, 0), count - 1)
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc private func clicked(_ sender: Any?) {
        guard table.clickedRow >= 0 else { return }
        choose(table.clickedRow)
    }

    private func choose(_ index: Int) {
        if let line {
            guard let target = line.target else { return }
            close()
            onLine(target)
            return
        }
        guard rows.indices.contains(index) else { return }
        let item = rows[index].item
        close()
        onChoose(item)
    }

    // MARK: the rows

    private func refresh() {
        let text = field.stringValue
        if case .line(let number) = Palette.query(text) {
            line = Palette.lineRow(number, lines: lines)
            rows = []
        } else {
            line = nil
            rows = Palette.rows(text, items: items)
        }
        table.reloadData()
        if numberOfRows(in: table) > 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        layoutPanel()
        let count = rows.count
        let announcement = line?.title ?? (count == 0 ? "No results" : count == 1 ? "1 result" : "\(count) results")
        NSAccessibility.post(
            element: field,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    /// As tall as its rows, up to `shownRows`, growing down from the top it opened at.
    private func layoutPanel() {
        let count = min(numberOfRows(in: table), Self.shownRows)
        let list = count > 0 ? CGFloat(count) * Self.rowHeight + 8 : 0
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = Self.fieldArea + list
        frame.origin.y = top - frame.height
        panel.setFrame(frame, display: true)
        let inset: CGFloat = 10
        field.frame = NSRect(
            x: inset,
            y: frame.height - Self.fieldArea + 8,
            width: frame.width - 2 * inset,
            height: Self.fieldArea - 16
        )
        scroll.frame = NSRect(x: 4, y: 4, width: frame.width - 8, height: max(0, list - 4))
        scroll.isHidden = count == 0
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if line != nil { return 1 }
        // Nothing matching says so in a row, unless nothing is typed and there is nothing to list.
        if rows.isEmpty { return field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1 }
        return rows.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        line == nil && rows.indices.contains(row)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let line {
            return PaletteRowView(
                symbol: "arrow.right.to.line",
                title: NSAttributedString(string: line.title, attributes: Self.titleAttributes),
                detail: line.detail,
                keys: line.target == nil ? "" : "↩",
                dimmed: line.target == nil
            )
        }
        guard rows.indices.contains(row) else {
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
            return PaletteRowView(
                symbol: "magnifyingglass",
                title: NSAttributedString(string: "Nothing matches “\(typed)”", attributes: Self.titleAttributes),
                detail: "Fewer letters may find it",
                keys: "",
                dimmed: true
            )
        }
        let shown = rows[row]
        let symbol: String
        switch shown.item.kind {
        case .file: symbol = "doc.text"
        case .annotation: symbol = "text.bubble"
        case .command: symbol = "command"
        }
        return PaletteRowView(
            symbol: symbol,
            title: Self.marked(shown.item.title, shown.marks),
            detail: shown.item.detail,
            keys: shown.item.keys,
            dimmed: false
        )
    }

    private static let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
    ]

    /// The title with the letters typed in bold, so they are marked by weight and not by colour alone.
    private static func marked(_ title: String, _ marks: [Int]) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: titleAttributes)
        let string = title as NSString
        let bold = NSFont.systemFont(ofSize: 13, weight: .bold)
        for offset in marks where offset < string.length {
            text.addAttribute(.font, value: bold, range: string.rangeOfComposedCharacterSequence(at: offset))
        }
        return text
    }
}

/// One row of the palette: an icon, the title, a quieter detail, and a command's keys at the end.
private final class PaletteRowView: NSTableCellView {
    init(symbol: String, title: NSAttributedString, detail: String, keys: String, dimmed: Bool) {
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let name = NSTextField(labelWithAttributedString: title)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let quiet = NSTextField(labelWithString: detail)
        quiet.font = .systemFont(ofSize: 11)
        quiet.textColor = .secondaryLabelColor
        quiet.lineBreakMode = .byTruncatingHead
        quiet.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        let key = NSTextField(labelWithString: keys)
        key.font = .systemFont(ofSize: 12)
        key.textColor = .secondaryLabelColor
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        if dimmed { name.textColor = .secondaryLabelColor }
        textField = name
        imageView = icon
        let row = NSStackView(views: [icon, name, quiet, NSView(), key])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityLabel([title.string, detail, keys].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}
