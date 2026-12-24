import FolioKit
import Foundation

/// The files one window works on: a single document, or the files of a set. It resolves
/// file ids and relays each file's change events; for a set it
/// also reads the set again twice a second (off the main thread), so `folio set add` in a terminal and a
/// `git checkout` in a worktree show up in the window. The files under the set's folders are followed from
/// what the file system says changed (`FolderWatcher`), so reading the set does not walk them; once a
/// minute they are walked anyway, for anything it did not say.
final class Workspace {
    struct Entry {
        let document: Document
        /// Path relative to the root, as the sidebar shows it.
        let name: String
        /// The repo's name; a set groups its files by it. For a file in one of the set's folders,
        /// that folder's name.
        let group: String
        /// In one of the set's folders, rather than added on its own.
        var inFolder = false
        /// The checkout the file is in (where its sidecar lives), and what that has checked out.
        var root = URL(fileURLWithPath: "/")
        var branch: String?
        var worktree = false

        /// What the sidebar heads the file's group with; nil for a file in a set folder, which is
        /// listed under its folder's name instead.
        var checkout: SidebarTree.Checkout? {
            inFolder ? nil : SidebarTree.Checkout(root: root.path, repo: group, branch: branch, worktree: worktree)
        }
    }

    /// The set's name; nil for a single file.
    let setName: String?
    private(set) var entries: [Entry]
    /// The tags that make a task item open (`Rust.SetInfo.tags`).
    private(set) var tags: [OpenTag] = OpenTag.defaults

    /// A file's change event, and the id of the file.
    var onEvent: ((_ event: Document.Event, _ id: String) -> Void)?
    /// The set's list of files changed (added, removed or reordered).
    var onChange: (() -> Void)?

    private var manifest: URL?
    private var timer: Timer?
    /// The markdown files known to be in each of the set's folders (by the folder's path), kept from the file
    /// system's changes rather than walked each time the set is read.
    private var known: [String: Set<String>] = [:]
    private var watcher: FolderWatcher?
    /// A reading of the set is under way (`pollManifest`), and how many times the set's files changed here
    /// (read again, or a folder's files followed), so a reading that took a while is not applied over newer.
    private var polling = false
    private var version = 0
    /// Readings since start: every `walkEvery`th walks the folders.
    private var ticks = 0
    private static let walkEvery = 120

    init(single document: Document) {
        setName = nil
        entries = [Entry(document: document, name: document.file.lastPathComponent, group: "")]
        entries.forEach(wire)
    }

    init(set info: Rust.SetInfo) {
        setName = info.name
        manifest = info.manifest
        tags = info.tags
        let inFolder = Set(info.folders.flatMap { $0.files.map(\.id) })
        entries = info.allFiles.map { Self.entry($0, inFolder: inFolder.contains($0.id)) }
        entries.forEach(wire)
        known = Self.known(info)
    }

    var documents: [Document] { entries.map(\.document) }

    /// The file for an id; no id means the first.
    func document(id: String?) -> Document? {
        guard let id else { return entries.first?.document }
        return entries.first { $0.document.id == id }?.document
    }

    func startWatching() {
        for entry in entries { entry.document.startWatching() }
        guard manifest != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.pollManifest() }
        watchFolders()
    }

    func stopWatching() {
        for entry in entries { entry.document.stopWatching() }
        timer?.invalidate()
        timer = nil
        watcher?.stop()
        watcher = nil
    }

    /// Reads the manifest again. Files that are still in the set keep their Document, so
    /// their watchers and the window's state carry on.
    func reload() {
        guard let setName, let info = try? Rust.setLoad(setName, known: knownLists) else { return }
        version += 1
        apply(info)
    }

    /// The set as it was just read.
    private func apply(_ info: Rust.SetInfo) {
        let folders = Set(known.keys)
        known = Self.known(info)
        // A folder added to the set, or taken out of it.
        if Set(known.keys) != folders, timer != nil { watchFolders() }
        let inFolder = Set(info.folders.flatMap { $0.files.map(\.id) })
        // The window needs a file to show: when the last one goes (its folder emptied), the list
        // stays as it was until there is a file again.
        guard !info.allFiles.isEmpty else { return }
        let before = entries.map(Self.signature)
        // Read on every tick, so look files up by id.
        let current = Dictionary(entries.map { ($0.document.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [Entry] = []
        for file in info.allFiles {
            if let kept = current[file.id], kept.document.file == file.path {
                next.append(
                    Entry(
                        document: kept.document,
                        name: file.name,
                        group: file.group,
                        inFolder: inFolder.contains(file.id),
                        root: file.root,
                        branch: file.branch,
                        worktree: file.worktree
                    )
                )
            } else {
                let entry = Self.entry(file, inFolder: inFolder.contains(file.id))
                wire(entry)
                entry.document.startWatching()
                next.append(entry)
            }
        }
        for gone in entries where !next.contains(where: { $0.document === gone.document }) {
            gone.document.stopWatching()
        }
        let tagsChanged = tags != info.tags
        tags = info.tags
        entries = next
        if entries.map(Self.signature) != before || tagsChanged { onChange?() }
    }

    // MARK: private

    private func pollManifest() {
        guard manifest != nil, let setName, !polling else { return }
        // The set is read again each time: `folio set add` changes the manifest, and a `git checkout`
        // changes the branch a group is headed with. `apply` says when it changed. The folders' files are
        // the ones known; once in a while the folders are walked instead, which can take a while: so not on
        // the main thread, and not again before the last reading is in.
        ticks += 1
        let walk = ticks.isMultiple(of: Self.walkEvery)
        let lists = knownLists
        polling = true
        let reading = version
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let info = walk ? try? Rust.setLoad(setName) : try? Rust.setLoad(setName, known: lists)
            DispatchQueue.main.async {
                guard let self else { return }
                self.polling = false
                // A window that stopped watching (it closed) takes no more readings, and one whose files
                // changed meanwhile (read again after an action here, a folder's files followed) is newer.
                if let info, self.timer != nil, self.version == reading { self.apply(info) }
            }
        }
    }

    /// The file system says what changed under the set's `folder`: its files are followed, and the next
    /// reading of the set shows them. A subfolder that came, went or moved is walked, off the main thread.
    private func folderChanged(_ folder: String, _ events: [FolderWatch.Event]) {
        guard let files = known[folder] else { return }
        let after = FolderWatch.apply(events, to: files, folder: folder) { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
        }
        update(folder, to: after.files)
        for subfolder in after.rescan {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let found = (try? Rust.scanFolder(subfolder)) ?? []
                DispatchQueue.main.async {
                    guard let self, let files = self.known[folder] else { return }
                    self.update(folder, to: FolderWatch.replacing(subfolder, with: found, in: files))
                }
            }
        }
    }

    private func update(_ folder: String, to files: Set<String>) {
        guard known[folder] != files else { return }
        known[folder] = files
        version += 1
    }

    private func watchFolders() {
        watcher?.stop()
        watcher = FolderWatcher(folders: Array(known.keys)) { [weak self] folder, events in
            self?.folderChanged(folder, events)
        }
    }

    private var knownLists: [String: [String]] { known.mapValues { Array($0) } }

    /// The files of each of the set's folders, as the set was read.
    private static func known(_ info: Rust.SetInfo) -> [String: Set<String>] {
        Dictionary(
            info.folders.map { ($0.path.path, Set($0.files.map(\.path.path))) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func wire(_ entry: Entry) {
        let document = entry.document
        document.onEvent = { [weak self, weak document] event in
            guard let document else { return }
            self?.onEvent?(event, document.id)
        }
    }

    private static func entry(_ file: Rust.SetFile, inFolder: Bool = false) -> Entry {
        Entry(
            document: Document(file: file.path, sidecar: file.sidecar, id: file.id),
            name: file.name,
            group: file.group,
            inFolder: inFolder,
            root: file.root,
            branch: file.branch,
            worktree: file.worktree
        )
    }

    /// What the window shows of an entry: when it changes, the sidebar is rebuilt.
    private static func signature(_ entry: Entry) -> String {
        "\(entry.document.id)|\(entry.name)|\(entry.group)|\(entry.root.path)|\(entry.branch ?? "")|\(entry.worktree)"
    }
}
