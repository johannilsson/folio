import CFolio
import Foundation

public struct RustError: LocalizedError, CustomStringConvertible {
    public let description: String
    public var errorDescription: String? { description }

    public init(description: String) {
        self.description = description
    }
}

/// Swift face of libfolio (src/ffi.rs): the same anchoring and accept code the CLI uses.
public enum Rust {
    /// Where the sidecar of the markdown file at `file` goes.
    public static func sidecarPath(for file: String) throws -> String {
        try text(folio_sidecar_path(file))
    }

    /// What an annotation or a passage is found by in a document.
    public struct Anchor: Encodable {
        public let id: String
        let contextBefore: String
        let target: String?

        public init(id: String, contextBefore: String, target: String?) {
            self.id = id
            self.contextBefore = contextBefore
            self.target = target
        }
    }

    /// Where an annotation or a passage is in a document.
    public struct Place: Equatable {
        /// In UTF-16 units.
        public let range: NSRange
        /// It fits more than one place, and `range` is the first of them.
        public let isAmbiguous: Bool
    }

    /// Where each of `anchors` is in the markdown `doc`, by id. One that is not found is left out.
    public static func anchor(_ anchors: [Anchor], in doc: String) throws -> [String: Place] {
        struct Found: Decodable {
            let id: String
            let charFrom: Int?
            let charTo: Int?
            let ambiguous: Bool?
        }
        var places: [String: Place] = [:]
        for found in try answer(folio_anchor(doc, json(anchors), true), as: [Found].self) {
            guard let from = found.charFrom, let to = found.charTo else { continue }
            places[found.id] = Place(
                range: NSRange(location: from, length: max(0, to - from)),
                isAmbiguous: found.ambiguous == true
            )
        }
        return places
    }

    /// The words a selection is anchored by, as rendered text.
    public struct RenderedSelection: Equatable, Decodable {
        /// Empty for a point.
        public let target: String
        /// The 30 characters before it, or as many more as it takes to be found nowhere else.
        public let contextBefore: String
    }

    /// The selection `range` (UTF-16, as the text view has it) of the markdown `doc` as rendered text,
    /// which is what agents and the preview anchor by: the selected words and enough of the
    /// text before them to find them by, without markdown syntax. An empty range is a point, which has only the words
    /// before it. Nil when none of it is rendered text.
    public static func renderedSelection(doc: String, range: NSRange) throws -> RenderedSelection? {
        let json = try text(folio_rendered_selection(doc, range.location, range.upperBound))
        return json == "{}" ? nil : try decode(json)
    }

    /// The task items of the markdown tagged #investigate, #waiting or #replied (src/wiki.rs). `tags` are the names the
    /// set lists.
    public static func openItems(in doc: String, tags: [String] = []) throws -> [OpenItem] {
        struct Answer: Decodable { let items: [OpenItem] }
        return try answer(folio_open_items(doc, json(tags)), as: Answer.self).items
    }

    /// The `folio://` links of the markdown, none in a fenced block of code (src/wiki.rs, as `folio refs` finds them).
    public static func references(in doc: String) throws -> [WikiReferences.Reference] {
        struct Answer: Decodable { let references: [WikiReferences.Reference] }
        return try answer(folio_references(doc), as: Answer.self).references
    }

    /// The `folio://` link `url` as the engine reads it (src/wiki.rs), nil when it is not one.
    static func parseLink(_ url: String) throws -> FolioLink? {
        struct Answer: Decodable { let link: FolioLink? }
        return try answer(folio_parse_link(url), as: Answer.self).link
    }

    /// The markdown with the task item on `line` (1-based) ticked. Throws when that line is not an open item.
    public static func tickItem(in doc: String, line: Int) throws -> String {
        struct Answer: Decodable { let doc: String }
        return try answer(folio_tick_item(doc, line), as: Answer.self).doc
    }

    /// What accepting an annotation gives.
    public struct Accepted: Decodable {
        /// The patched markdown, nil when accepting changes nothing in it.
        public let doc: String?
        /// The new sidecar text.
        public let sidecar: String
    }

    /// Applies the annotation `id` to the markdown and resolves it in the sidecar.
    public static func accept(doc: String, sidecarJSON: String, id: String) throws -> Accepted {
        try answer(folio_accept(doc, sidecarJSON, id))
    }

    /// What an edit of a sidecar gives.
    public struct Edited: Decodable {
        /// The new sidecar text.
        public let sidecar: String
        /// The id of the annotation or reply the edit created.
        public let id: String?
    }

    /// Applies one edit to the sidecar text.
    public static func edit(sidecarJSON: String, edit: SidecarEdit) throws -> Edited {
        let body = String(decoding: try JSONSerialization.data(withJSONObject: edit.object), as: UTF8.self)
        return try answer(folio_edit(sidecarJSON, body))
    }

    // MARK: Claude

    /// Runs the MCP server on stdin and stdout until Claude closes them (`Folio --mcp`). The exit code.
    public static func mcpServe() -> Int32 {
        folio_mcp_serve()
    }

    /// Whether the person lets MCP clients in (Allow MCP Clients in Settings ▸ Agents); off until they turn it on.
    public static var mcpAllowed: Bool {
        folio_mcp_allowed()
    }

    /// Lets MCP clients in, or shuts them out again.
    public static func setMCPAllowed(_ on: Bool) throws {
        try run(folio_mcp_set_allowed(on))
    }

    /// Starts answering the MCP server's questions about this app (src/live.rs). `handler` gets each
    /// request as JSON and returns the response as a `malloc`ed JSON string; it runs on another thread.
    public static func appListen(_ handler: @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?)
        throws
    {
        try run(folio_app_listen(handler))
    }

    /// Stops answering: the app is quitting.
    public static func appStop() {
        folio_app_stop()
    }

    /// What to run or paste to register `executable --mcp` in a tool.
    public struct Snippet: Decodable {
        /// The tool it is for.
        public let name: String
        /// Where it goes.
        public let hint: String
        public let text: String
        /// Set when Folio can write it itself: the id for `connectMCP`, and the file it writes.
        public let client: String?
        public let config: String?
    }

    /// How to register `executable --mcp` in each tool Folio knows, and in any other.
    public static func mcpSnippets(executable: String) throws -> [Snippet] {
        struct Answer: Decodable { let snippets: [Snippet] }
        return try answer(folio_mcp_snippets(executable), as: Answer.self).snippets
    }

    /// What registering the MCP server in a tool did.
    public struct Connection: Decodable {
        public enum Change: String, Decodable {
            case added, updated, unchanged
        }

        /// The file it is written in.
        public let config: String
        public let change: Change
    }

    /// Registers `executable --mcp` as the MCP server of `client` ("claude" for Claude desktop, or "codex").
    /// The tool has to be restarted to see a change.
    public static func connectMCP(client: String, executable: String) throws -> Connection {
        try answer(folio_mcp_connect(client, executable))
    }

    // MARK: agent skill

    /// Whether the skill is installed for the agents found.
    public static func skillStatus() throws -> SkillStatus {
        try answer(folio_skill_status())
    }

    /// Installs or updates the skill this build ships, for the agents found.
    public static func installSkill() throws -> SkillStatus {
        try answer(folio_skill_install())
    }

    // MARK: sets

    /// A file of a set, as the sidebar shows it.
    public struct SetFile: Decodable {
        public let id: String
        /// Path relative to the root, as the sidebar shows it.
        public let name: String
        /// The repo's name (the root's folder when it is not a checkout); files are grouped by it.
        public let group: String
        public let path: URL
        public let sidecar: URL
        /// Where the sidecars live. Worktrees of one repo share `group` but not `root`.
        public let root: URL
        /// The branch the root has checked out, if it is a checkout with a readable `HEAD`.
        public let branch: String?
        /// The root is a linked worktree, not the repo's main checkout.
        public let worktree: Bool

        private enum CodingKeys: String, CodingKey {
            case id, name, group, path, root, branch, worktree
            case sidecar = "folioPath"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            group = try container.decode(String.self, forKey: .group)
            path = try container.decodeFileURL(forKey: .path)
            sidecar = try container.decodeFileURL(forKey: .sidecar)
            root = try container.decodeFileURL(forKey: .root)
            branch = try container.decodeIfPresent(String.self, forKey: .branch)
            worktree = try container.decode(Bool.self, forKey: .worktree)
        }
    }

    /// A folder in the set, with its markdown files as they were on disk when the set was loaded.
    public struct SetFolder: Decodable {
        public let id: String
        /// The folder's own name, as the sidebar heads it.
        public let name: String
        public let path: URL
        /// Each named by its path in the folder ("research/b.md"), grouped under the folder's name.
        public let files: [SetFile]

        private enum CodingKeys: CodingKey {
            case id, name, path, files
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            path = try container.decodeFileURL(forKey: .path)
            files = try container.decode([SetFile].self, forKey: .files)
        }
    }

    /// A set, as the window needs it.
    public struct SetInfo: Decodable {
        public let name: String
        /// The set's JSON file, watched so that `folio set add` from a terminal shows up.
        public let manifest: URL
        /// The files added one by one.
        public let files: [SetFile]
        public let folders: [SetFolder]
        /// The tags that make a task item open, in the order the Open list shows them.
        public let tags: [OpenTag]

        /// Every file the window shows: the files added one by one, then each folder's.
        public var allFiles: [SetFile] { files + folders.flatMap(\.files) }

        private enum CodingKeys: CodingKey {
            case name, manifest, files, folders, tags
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            manifest = try container.decodeFileURL(forKey: .manifest)
            files = try container.decode([SetFile].self, forKey: .files)
            folders = try container.decode([SetFolder].self, forKey: .folders)
            tags = try container.decode([OpenTag].self, forKey: .tags)
        }
    }

    /// The names of the sets there are.
    public static func setNames() throws -> [String] {
        struct Answer: Decodable { let names: [String] }
        return try answer(folio_set_names(), as: Answer.self).names
    }

    /// The set, its folders walked on disk.
    public static func setLoad(_ name: String) throws -> SetInfo {
        try answer(folio_set_load(name))
    }

    /// The set, without walking the folders in `known` (by path): their files are the ones given, known from
    /// watching the folder. A folder not in it (one just added to the set) is walked.
    public static func setLoad(_ name: String, known: [String: [String]]) throws -> SetInfo {
        try answer(folio_set_load_known(name, json(known)))
    }

    /// The markdown files under `folder`, found and ordered as a set folder's are.
    public static func scanFolder(_ folder: String) throws -> [String] {
        struct Answer: Decodable { let files: [String] }
        return try answer(folio_scan_folder(folder), as: Answer.self).files
    }

    /// Whether a set's `folder` lists the file at `path`, or, when `isFolder`, whether its walk reaches the folder
    /// at `path` (`set::listed`, `set::walked`): by the path alone, as `scanFolder` would find it.
    public static func setListed(_ path: String, in folder: String, isFolder: Bool) -> Bool {
        folio_set_listed(folder, path, isFolder)
    }

    /// Adds files to the set, creating it if needed. Files already in it are skipped.
    public static func setAdd(_ name: String, files: [URL]) throws {
        try run(folio_set_add(name, json(files.map(\.path)), nil))
    }

    /// Takes files out of the set. Fails for one that is not in it.
    public static func setRemove(_ name: String, files: [URL]) throws {
        try run(folio_set_remove(name, json(files.map(\.path))))
    }

    /// Moves the files of `group` to place `to` among the set's groups.
    public static func setMoveGroup(_ name: String, group: String, to: Int) throws {
        try run(folio_set_move_group(name, group, max(0, to)))
    }

    /// Deletes the set's manifest. The files and their sidecars stay.
    public static func setDelete(_ name: String) throws {
        try run(folio_set_delete(name))
    }

    // MARK: calling the library

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func decode<Answer: Decodable>(_ json: String, as type: Answer.Type = Answer.self) throws -> Answer {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: Data(json.utf8))
        } catch {
            throw RustError(description: "unexpected result from libfolio: \(error)")
        }
    }

    /// What a function answers, read from its JSON.
    private static func answer<Answer: Decodable>(
        _ pointer: UnsafeMutablePointer<CChar>?,
        as type: Answer.Type = Answer.self
    ) throws -> Answer {
        try decode(text(pointer), as: type)
    }

    /// Calls a function whose answer says nothing but that it worked.
    private static func run(_ pointer: UnsafeMutablePointer<CChar>?) throws {
        _ = try text(pointer)
    }

    /// Copies the result out, frees it, and turns `{"error": ...}` into a thrown error.
    private static func text(_ pointer: UnsafeMutablePointer<CChar>?) throws -> String {
        guard let pointer else { throw RustError(description: "libfolio returned null") }
        defer { folio_free(pointer) }
        let text = String(cString: pointer)
        struct Failure: Decodable { let error: String }
        if text.hasPrefix(#"{"error""#), let failure = try? JSONDecoder().decode(Failure.self, from: Data(text.utf8)) {
            throw RustError(description: failure.error)
        }
        return text
    }
}

extension KeyedDecodingContainer {
    /// A file libfolio names by its path (`URL`'s own decoding reads an address).
    fileprivate func decodeFileURL(forKey key: Key) throws -> URL {
        URL(fileURLWithPath: try decode(String.self, forKey: key))
    }
}
