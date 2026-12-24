import AppKit
import FolioKit

/// The source list of a set window: the set's files grouped by repo, each with its count
/// of unresolved annotations, then each of the set's folders as a tree of its markdown files.
/// The repo headings can be dragged to reorder the groups.
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Row {
        /// A checkout's heading.
        case checkout(String)
        /// The heading of one of the set's folders, by its group. Clicking it folds or unfolds the whole folder.
        case setFolder(String, folded: Bool)
        /// A folder in one of the set's folders. Clicking it folds or unfolds its files.
        case subfolder(Subfolder)
        /// `depth` is how far below its set folder a file is (0 for a file added on its own).
        case file(id: String, name: String, pending: Int, depth: Int)

        var fileID: String? {
            if case .file(let id, _, _, _) = self { return id }
            return nil
        }
    }

    private struct Subfolder {
        let name: String
        /// The set folder it is in, and where in it.
        let group: String
        let path: String
        /// 1 is directly in the set folder.
        let depth: Int
        let folded: Bool
    }

    private let workspace: Workspace
    private var rows: [Row] = []
    private let table = NSTableView()

    /// The user picked a file.
    var onSelect: ((String) -> Void)?
    /// The + button, and "Remove from Set" for the selected file.
    var onAdd: (() -> Void)?
    var onRemove: ((String) -> Void)?
    /// A repo heading was dropped: its files move to place `to` among the groups.
    var onMoveGroup: ((_ group: String, _ to: Int) -> Void)?

    private static let groupType = NSPasteboard.PasteboardType("com.folio.sidebar-group")
    /// A file's mark (new, changed underneath), from the window controller, which keeps them.
    var mark: (String) -> SidebarTree.Mark? = { _ in nil }

    /// The subfolders folded away, by the set folder they are in: a reader's choice for this
    /// window, kept across reloads.
    private var collapsed: [String: Set<String>] = [:]
    /// The file the window shows, highlighted whenever its row is in the list (a folded folder
    /// can hide it).
    private var shownID: String?

    private let notice = NSTextField(wrappingLabelWithString: "")
    private var noticeShown = 0

    private var selecting = false

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: what the tests look at

    var fileIDs: [String] { rows.compactMap(\.fileID) }
    var headerTitles: [String] {
        rows.compactMap {
            switch $0 {
            case .checkout(let title), .setFolder(let title, _): return title
            case .subfolder, .file: return nil
            }
        }
    }
    var folderTitles: [String] {
        rows.compactMap { if case .subfolder(let folder) = $0 { return folder.name } else { return nil } }
    }
    /// The folded set folders and subfolders, by name.
    var collapsedTitles: [String] {
        rows.compactMap {
            switch $0 {
            case .setFolder(let name, folded: true): return name
            case .subfolder(let folder) where folder.folded: return folder.name
            default: return nil
            }
        }
    }
    var fileNames: [String] {
        rows.compactMap { if case .file(_, let name, _, _) = $0 { return name } else { return nil } }
    }
    var selectedID: String? {
        guard table.selectedRow >= 0 else { return nil }
        return rows[table.selectedRow].fileID
    }
    func badge(for id: String) -> Int? {
        for case .file(let rowID, _, let pending, _) in rows where rowID == id { return pending }
        return nil
    }
    /// The notice at the bottom, while it shows.
    var noticeText: String? { notice.isHidden ? nil : notice.stringValue }
    /// The selected row draws the soft grey selection with accent-colored text.
    var selectedRowIsSoft: Bool {
        guard let row = table.rowView(atRow: table.selectedRow, makeIfNecessary: false) as? SoftSelectionRowView else {
            return false
        }
        return !row.isEmphasized && row.isSelected
    }

    // MARK: view

    override func loadView() {
        table.style = .sourceList
        table.headerView = nil
        // A folded folder can hide the file on screen, leaving no row to highlight.
        table.allowsEmptySelection = true
        // The system size follows the "Sidebar icon size" setting, which can be as tight as 20pt.
        table.rowSizeStyle = .custom
        table.rowHeight = 34
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file")))
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.groupType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.target = self
        table.action = #selector(rowClicked)

        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        // Room at the bottom for the add button, which floats over the list.
        scroll.contentInsets = NSEdgeInsets(top: 10, left: 0, bottom: 52, right: 0)

        // A single circled plus at the bottom-left with no bar behind it, as in Preview and
        // other recent system sidebars. Removing a file is in the row's context menu and the
        // File menu.
        let add = NSButton()
        add.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: "Add Files to Set…")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        add.isBordered = false
        add.contentTintColor = .secondaryLabelColor
        add.toolTip = "Add Files to Set…"
        add.target = self
        add.action = #selector(addClicked)

        // What changed on disk in the set's folders, for a few seconds.
        notice.font = .systemFont(ofSize: 11)
        notice.textColor = .secondaryLabelColor
        notice.maximumNumberOfLines = 2
        notice.isHidden = true

        let root = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        add.translatesAutoresizingMaskIntoConstraints = false
        notice.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)
        root.addSubview(add)
        root.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            notice.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            notice.bottomAnchor.constraint(equalTo: add.topAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            add.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            add.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
        reload()
    }

    // The sidebar runs under the title bar, so the list starts below it (and the traffic lights).
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let scroll = table.enclosingScrollView else { return }
        let top = view.safeAreaInsets.top + 6
        guard scroll.contentInsets.top != top else { return }
        scroll.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: scroll.contentInsets.bottom, right: 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @objc private func addClicked() { onAdd?() }

    // MARK: content

    /// Rebuilds the rows, keeping the selection where the file still exists.
    func reload() {
        let keep = shownID
        let picked = workspace.entries.filter { !$0.inFolder }
        let inFolders = workspace.entries.filter(\.inFolder)
        // Checkout headings (repo and branch) only earn their space when the set spans several
        // checkouts, or has folders too.
        let headings = SidebarTree.headings(picked.compactMap(\.checkout))
        let multiRoot = Set(picked.map(\.root)).count > 1 || (!picked.isEmpty && !inFolders.isEmpty)
        var next: [Row] = []
        var root: URL?
        for entry in picked {
            if multiRoot, entry.root != root {
                root = entry.root
                next.append(.checkout(headings[entry.root.path] ?? entry.group))
            }
            next.append(
                .file(id: entry.document.id, name: entry.name, pending: entry.document.pendingCount(), depth: 0)
            )
        }
        // Each folder under its name, its files as a tree (they come in tree order, folder by folder).
        var start = inFolders.startIndex
        while start < inFolders.endIndex {
            let name = inFolders[start].group
            let end = inFolders[start...].firstIndex { $0.group != name } ?? inFolders.endIndex
            let files = Array(inFolders[start..<end])
            next.append(.setFolder(name, folded: collapsed[name]?.contains("") == true))
            for row in SidebarTree.rows(files.map(\.name), collapsed: collapsed[name] ?? []) {
                switch row {
                case .folder(let folder, let path, let depth, let folded):
                    next.append(
                        .subfolder(Subfolder(name: folder, group: name, path: path, depth: depth, folded: folded))
                    )
                case .file(let index, let file, let depth):
                    let entry = files[index]
                    next.append(
                        .file(id: entry.document.id, name: file, pending: entry.document.pendingCount(), depth: depth)
                    )
                }
            }
            start = end
        }
        rows = next
        // Reloading drops the selection and the table selects the first row again, which
        // must not be taken for the user picking that file.
        selecting = true
        table.reloadData()
        selecting = false
        if let keep { highlight(keep) } else if let first = fileIDs.first { highlight(first) }
    }

    /// Folds a subfolder of a set folder away, or unfolds it; `path` "" is the set folder itself.
    func toggleFolder(group: String, path: String) {
        if collapsed[group, default: []].remove(path) == nil { collapsed[group, default: []].insert(path) }
        reload()
    }

    /// Folds a set folder or subfolder by its name, for the tests.
    func toggleFolder(named name: String) {
        for row in rows {
            switch row {
            case .subfolder(let folder) where folder.name == name:
                return toggleFolder(group: folder.group, path: folder.path)
            case .setFolder(name, _): return toggleFolder(group: name, path: "")
            default: continue
            }
        }
    }

    @objc private func rowClicked() {
        guard table.clickedRow >= 0 else { return }
        switch rows[table.clickedRow] {
        case .subfolder(let folder): toggleFolder(group: folder.group, path: folder.path)
        case .setFolder(let group, _): toggleFolder(group: group, path: "")
        default: break
        }
    }

    /// Highlights a file without announcing it, for when the page moved on its own. A folded
    /// folder the file is in unfolds, so it shows.
    func select(_ id: String) {
        if let entry = workspace.entries.first(where: { $0.document.id == id }), entry.inFolder {
            let folders = SidebarTree.folders(containing: entry.name)
            if !collapsed[entry.group, default: []].isDisjoint(with: folders) {
                collapsed[entry.group]?.subtract(folders)
                shownID = id
                selecting = true
                table.deselectAll(nil)
                selecting = false
                reload()
                return
            }
        }
        highlight(id)
    }

    /// Highlights the file's row, or none while a folded folder hides it.
    private func highlight(_ id: String) {
        shownID = id
        selecting = true
        if let index = rows.firstIndex(where: { $0.fileID == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        selecting = false
    }

    /// Shows a line about files that changed on disk for a while; a newer one replaces it.
    func showNotice(_ text: String) {
        noticeShown += 1
        let shown = noticeShown
        notice.stringValue = text
        notice.isHidden = false
        setBottomInset(96)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, noticeShown == shown else { return }
            notice.isHidden = true
            setBottomInset(52)
        }
    }

    /// Room at the bottom of the list for what floats over it.
    private func setBottomInset(_ bottom: CGFloat) {
        guard let scroll = table.enclosingScrollView else { return }
        let insets = scroll.contentInsets
        scroll.contentInsets = NSEdgeInsets(top: insets.top, left: 0, bottom: bottom, right: 0)
    }

    /// What clicking the file does: highlight it and open it.
    func choose(_ id: String) {
        select(id)
        onSelect?(id)
    }

    /// The heading of a checkout: only these are dragged, as set folders are not groups of the set's files.
    private func checkout(at row: Int) -> String? {
        if case .checkout(let title) = rows[row] { return title }
        return nil
    }

    /// What dropping the heading of `group` above `row` (a heading, or the end of the list) does.
    func moveGroup(_ group: String, toRow row: Int) {
        let titles = rows.indices.compactMap(checkout(at:))
        guard let from = titles.firstIndex(of: group) else { return }
        let before = (0..<min(row, rows.count)).compactMap(checkout(at:)).count
        let to = before > from ? before - 1 : before
        if to != from { onMoveGroup?(group, to) }
    }

    // MARK: NSTableViewDataSource / Delegate

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let title = checkout(at: row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(title, forType: Self.groupType)
        return item
    }

    func tableView(
        _ tableView: NSTableView,
        validateDrop info: NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table,
            info.draggingPasteboard.string(forType: Self.groupType) != nil
        else { return [] }
        // A group goes between groups: above the next heading, or at the end of the list.
        let target = (min(row, rows.count)..<rows.count).first { checkout(at: $0) != nil } ?? rows.count
        tableView.setDropRow(target, dropOperation: .above)
        return .move
    }

    func tableView(
        _ tableView: NSTableView,
        acceptDrop info: NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let group = info.draggingPasteboard.string(forType: Self.groupType) else { return false }
        moveGroup(group, toRow: row)
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .checkout, .setFolder: return 36
        case .subfolder: return 26
        case .file: return tableView.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SoftSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        switch rows[row] {
        case .checkout, .setFolder: return true
        case .subfolder, .file: return false
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows[row].fileID != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .checkout(let title): return headingCell(title).cell
        case .setFolder(let title, let folded): return setFolderCell(title, folded: folded)
        case .subfolder(let folder): return subfolderCell(folder)
        case .file(let id, let name, let pending, let depth):
            return fileCell(id: id, name: name, pending: pending, depth: depth)
        }
    }

    private func headingCell(_ title: String) -> (cell: NSTableCellView, label: NSTextField) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        // Repo folder names can be long: cut them short rather than run into the edge.
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = title
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let cell = NSTableCellView()
        cell.textField = label
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        // Indented to line up with the file icons below, and sitting near the bottom of its
        // row so there is air above the heading and it stays close to its own files.
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 22),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4),
        ])
        return (cell, label)
    }

    /// A set folder's heading folds the folder: its chevron sits in the indent before it.
    private func setFolderCell(_ title: String, folded: Bool) -> NSTableCellView {
        let (cell, label) = headingCell(title)
        let chevron = Self.chevron(folded: folded)
        chevron.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -4),
            chevron.centerYAnchor.constraint(equalTo: label.centerYAnchor),
        ])
        return cell
    }

    private func subfolderCell(_ folder: Subfolder) -> NSTableCellView {
        let chevron = Self.chevron(folded: folder.folded)
        let icon = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: folder.name)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = folder.name
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [chevron, icon, label])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        let cell = NSTableCellView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(
                equalTo: cell.leadingAnchor,
                constant: Self.indent * CGFloat(folder.depth - 1)
            ),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func fileCell(id: String, name: String, pending: Int, depth: Int) -> NSTableCellView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: name)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = name
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let count = NSTextField(labelWithString: pending > 0 ? String(pending) : "")
        count.font = .systemFont(ofSize: 11, weight: .medium)
        count.textColor = .secondaryLabelColor
        count.isHidden = pending == 0
        count.toolTip = "\(pending) pending"
        count.setContentHuggingPriority(.required, for: .horizontal)

        // New since the window opened, or changed since the reader last looked at it.
        let marked = NSTextField(labelWithString: "")
        marked.textColor = AnnotationStyle.accent
        switch mark(id) {
        case .new:
            marked.stringValue = "NEW"
            marked.font = .systemFont(ofSize: 9, weight: .bold)
            marked.toolTip = "Added since the window opened"
        case .changed:
            marked.stringValue = "●"
            marked.font = .systemFont(ofSize: 8)
            marked.toolTip = "Changed on disk"
        case nil:
            marked.isHidden = true
        }
        marked.setContentHuggingPriority(.required, for: .horizontal)

        let stack = NSStackView(views: [icon, label, marked, count])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.alignment = .centerY
        let cell = NSTableCellView()
        cell.textField = label
        cell.imageView = icon
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.indent * CGFloat(depth)),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// The fold mark of a folder: pointing right while folded, down while open.
    private static func chevron(folded: Bool) -> NSImageView {
        let chevron = NSImageView(
            image: NSImage(
                systemSymbolName: folded ? "chevron.right" : "chevron.down",
                accessibilityDescription: folded ? "Folded" : "Unfolded"
            ) ?? NSImage()
        )
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.widthAnchor.constraint(equalToConstant: 10).isActive = true
        return chevron
    }

    /// How far a level of a folder's tree is indented.
    private static let indent: CGFloat = 14

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selecting else { return }
        // A click on empty space clears the selection: the shown file stays highlighted.
        if table.selectedRow < 0 {
            if let shownID { highlight(shownID) }
            return
        }
        if let id = selectedID {
            shownID = id
            onSelect?(id)
        }
    }

    // MARK: context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard table.clickedRow >= 0, let id = rows[table.clickedRow].fileID else { return }
        let reveal = NSMenuItem(title: "Show in Finder", action: #selector(reveal(_:)), keyEquivalent: "")
        reveal.target = self
        reveal.representedObject = id
        menu.addItem(reveal)
        let remove = NSMenuItem(title: "Remove from Set", action: #selector(removeFromMenu(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = id
        // A file in one of the set's folders is there because it is in the folder.
        remove.isEnabled =
            workspace.entries.count > 1 && workspace.entries.first { $0.document.id == id }?.inFolder == false
        menu.addItem(remove)
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let file = workspace.document(id: id)?.file else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    @objc private func removeFromMenu(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onRemove?(id) }
    }
}

/// A selected row as in Finder's sidebar: a soft grey rounded background with the name in the
/// accent color, instead of the strong accent fill with white text a key window gets by default.
final class SoftSelectionRowView: NSTableRowView {
    // Never emphasized, so the selection stays grey whether or not the window is active.
    override var isEmphasized: Bool {
        get { false }
        set {
            // The table sets it, and is not listened to.
        }
    }

    override var isSelected: Bool {
        didSet { tint() }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0), xRadius: 8, yRadius: 8).fill()
    }

    // The cell is added after the row view is created, so tint it when it arrives too.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        tint()
    }

    private func tint() {
        for case let cell as NSTableCellView in subviews {
            cell.textField?.textColor = isSelected ? AnnotationStyle.accent : .labelColor
            cell.imageView?.contentTintColor = isSelected ? AnnotationStyle.accent : .secondaryLabelColor
        }
    }
}
