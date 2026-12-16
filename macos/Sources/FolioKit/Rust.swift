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
    public static func sidecarPath(for file: String) throws -> String {
        try take(folio_sidecar_path(file))
    }

    /// `items` is the JSON request body of `/api/anchor`; the result is its JSON response.
    public static func anchor(doc: String, itemsJSON: String, raw: Bool) throws -> String {
        try take(folio_anchor(doc, itemsJSON, raw))
    }

    /// The selection `range` (UTF-16, as the text view has it) of the markdown `doc` as rendered text,
    /// which is what agents and the preview anchor by: the selected words and up to 30 characters
    /// before them, without markdown syntax. Nil when none of it is rendered text.
    public static func renderedSelection(doc: String, range: NSRange) throws -> (target: String, contextBefore: String)? {
        let out = try object(folio_rendered_selection(doc, range.location, range.upperBound))
        guard let target = out["target"] as? String, let context = out["context_before"] as? String else { return nil }
        return (target, context)
    }

    /// The task items of the markdown tagged #investigate, #waiting or #replied (src/wiki.rs). `tags` are the names the set lists.
    public static func openItems(in doc: String, tags: [String] = []) throws -> [OpenItem] {
        let tagsJSON = String(decoding: try JSONSerialization.data(withJSONObject: tags), as: UTF8.self)
        let out = try object(folio_open_items(doc, tagsJSON))
        return (out["items"] as? [[String: Any]] ?? []).compactMap { item in
            guard let line = (item["line"] as? NSNumber)?.intValue, let tag = item["tag"] as? String, let text = item["text"] as? String else { return nil }
            return OpenItem(line: line, tag: tag, text: text, url: item["url"] as? String, folio: item["folio"] as? String, note: item["note"] as? String)
        }
    }

    /// The `folio://` links of the markdown, none in a fenced block of code (src/wiki.rs, as `folio refs` finds them).
    public static func references(in doc: String) throws -> [WikiReferences.Reference] {
        let out = try object(folio_references(doc))
        return (out["references"] as? [[String: Any]] ?? []).compactMap { item in
            guard let line = (item["line"] as? NSNumber)?.intValue, let context = item["context"] as? String,
                  let label = item["label"] as? String, let link = FolioLink(fields: item) else { return nil }
            return WikiReferences.Reference(link: link, line: line, context: context, label: label)
        }
    }

    /// The fields of the `folio://` link `url` as the engine reads it (src/wiki.rs), nil when it is not one.
    static func parseLink(_ url: String) throws -> [String: Any]? {
        try object(folio_parse_link(url))["link"] as? [String: Any]
    }

    /// The markdown with the task item on `line` (1-based) ticked. Throws when that line is not an open item.
    public static func tickItem(in doc: String, line: Int) throws -> String {
        guard let ticked = try object(folio_tick_item(doc, line))["doc"] as? String else {
            throw RustError(description: "unexpected result from libfolio")
        }
        return ticked
    }

    /// The patched markdown (nil when accepting changes nothing in it) and the new
    /// sidecar text.
    public static func accept(doc: String, sidecarJSON: String, id: String) throws -> (doc: String?, sidecar: String) {
        let out = try take(folio_accept(doc, sidecarJSON, id))
        guard let obj = try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let sidecar = obj["sidecar"] as? String else {
            throw RustError(description: "unexpected accept result")
        }
        return (obj["doc"] as? String, sidecar)
    }

    /// Applies one editor action (see src/edit.rs) to the sidecar text. Returns the new
    /// sidecar text and the id of the annotation or reply the action created.
    public static func edit(sidecarJSON: String, edit: [String: Any]) throws -> (sidecar: String, id: String?) {
        let body = String(decoding: try JSONSerialization.data(withJSONObject: edit), as: UTF8.self)
        let out = try object(folio_edit(sidecarJSON, body))
        guard let sidecar = out["sidecar"] as? String else { throw RustError(description: "unexpected edit result") }
        return (sidecar, out["id"] as? String)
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
        _ = try object(folio_mcp_set_allowed(on))
    }

    /// Starts answering the MCP server's questions about this app (src/live.rs). `handler` gets each
    /// request as JSON and returns the response as a `malloc`ed JSON string; it runs on another thread.
    public static func appListen(_ handler: @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?) throws {
        _ = try object(folio_app_listen(handler))
    }

    public static func appStop() {
        folio_app_stop()
    }

    /// What to run or paste to register `executable --mcp` in a tool.
    public struct Snippet {
        public let name: String
        /// Where it goes.
        public let hint: String
        public let text: String
        /// Set when Folio can write it itself: the id for `connectMCP`, and the file it writes.
        public let client: String?
        public let config: String?
    }

    public static func mcpSnippets(executable: String) throws -> [Snippet] {
        guard let list = try object(folio_mcp_snippets(executable))["snippets"] as? [[String: Any]] else {
            throw RustError(description: "unexpected result from libfolio")
        }
        return list.compactMap { item in
            guard let name = item["name"] as? String, let hint = item["hint"] as? String, let text = item["text"] as? String else { return nil }
            return Snippet(name: name, hint: hint, text: text, client: item["client"] as? String, config: item["config"] as? String)
        }
    }

    /// Registers `executable --mcp` as the MCP server of `client` ("claude" for Claude desktop, or "codex").
    /// `change` is "added", "updated" or "unchanged"; the tool has to be restarted to see it.
    public static func connectMCP(client: String, executable: String) throws -> (config: String, change: String) {
        let out = try object(folio_mcp_connect(client, executable))
        guard let config = out["config"] as? String, let change = out["change"] as? String else {
            throw RustError(description: "unexpected result from libfolio")
        }
        return (config, change)
    }

    // MARK: agent skill

    /// Whether the skill is installed for the agents found.
    public static func skillStatus() throws -> SkillStatus {
        try skill(folio_skill_status())
    }

    /// Installs or updates the skill this build ships, for the agents found.
    public static func installSkill() throws -> SkillStatus {
        try skill(folio_skill_install())
    }

    private static func skill(_ ptr: UnsafeMutablePointer<CChar>?) throws -> SkillStatus {
        let out = try object(ptr)
        guard let state = (out["state"] as? String).flatMap(SkillStatus.State.init(rawValue:)),
              let list = out["places"] as? [[String: Any]] else {
            throw RustError(description: "unexpected result from libfolio")
        }
        let places = list.compactMap { item -> SkillStatus.Place? in
            guard let name = item["name"] as? String, let file = item["file"] as? String else { return nil }
            return SkillStatus.Place(name: name, file: file)
        }
        return SkillStatus(state: state, places: places)
    }

    // MARK: sets

    public struct SetFile {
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
    }

    /// A folder in the set, with its markdown files as they were on disk when the set was loaded.
    public struct SetFolder {
        public let id: String
        /// The folder's own name, as the sidebar heads it.
        public let name: String
        public let path: URL
        /// Each named by its path in the folder ("research/b.md"), grouped under the folder's name.
        public let files: [SetFile]
    }

    public struct SetInfo {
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
    }

    public static func setNames() throws -> [String] {
        try object(folio_set_names())["names"] as? [String] ?? []
    }

    /// The set, its folders walked on disk.
    public static func setLoad(_ name: String) throws -> SetInfo {
        try setInfo(name, object(folio_set_load(name)))
    }

    /// The set, without walking the folders in `known` (by path): their files are the ones given, known from
    /// watching the folder. A folder not in it (one just added to the set) is walked.
    public static func setLoad(_ name: String, known: [String: [String]]) throws -> SetInfo {
        let data = try JSONSerialization.data(withJSONObject: known)
        return try setInfo(name, object(folio_set_load_known(name, String(decoding: data, as: UTF8.self))))
    }

    /// The markdown files under `folder`, found and ordered as a set folder's are.
    public static func scanFolder(_ folder: String) throws -> [String] {
        try object(folio_scan_folder(folder))["files"] as? [String] ?? []
    }

    /// Whether a set's `folder` lists the file at `path`, or, when `isFolder`, whether its walk reaches the folder
    /// at `path` (`set::listed`, `set::walked`): by the path alone, as `scanFolder` would find it.
    public static func setListed(_ path: String, in folder: String, isFolder: Bool) -> Bool {
        folio_set_listed(folder, path, isFolder)
    }

    private static func setInfo(_ name: String, _ obj: [String: Any]) throws -> SetInfo {
        guard let manifest = obj["manifest"] as? String, let files = obj["files"] as? [[String: Any]] else {
            throw RustError(description: "unexpected set result")
        }
        let folders = obj["folders"] as? [[String: Any]] ?? []
        let tags = (obj["tags"] as? [[String: Any]])?.compactMap { tag -> OpenTag? in
            guard let name = tag["name"] as? String else { return nil }
            return OpenTag(name: name, label: tag["label"] as? String, colorName: tag["color"] as? String ?? "gray")
        } ?? OpenTag.defaults
        return SetInfo(
            name: name,
            manifest: URL(fileURLWithPath: manifest),
            files: files.compactMap(setFile),
            folders: folders.compactMap { folder in
                guard let id = folder["id"] as? String, let name = folder["name"] as? String,
                      let path = folder["path"] as? String, let files = folder["files"] as? [[String: Any]] else { return nil }
                return SetFolder(id: id, name: name, path: URL(fileURLWithPath: path), files: files.compactMap(setFile))
            },
            tags: tags
        )
    }

    private static func setFile(_ file: [String: Any]) -> SetFile? {
        guard let id = file["id"] as? String, let name = file["name"] as? String,
              let group = file["group"] as? String, let path = file["path"] as? String,
              let sidecar = file["folio_path"] as? String, let root = file["root"] as? String else { return nil }
        return SetFile(id: id, name: name, group: group, path: URL(fileURLWithPath: path), sidecar: URL(fileURLWithPath: sidecar),
                       root: URL(fileURLWithPath: root), branch: file["branch"] as? String, worktree: file["worktree"] as? Bool ?? false)
    }

    /// Adds files to the set, creating it if needed. Files already in it are skipped.
    public static func setAdd(_ name: String, files: [URL]) throws {
        _ = try object(folio_set_add(name, paths(files), nil))
    }

    public static func setRemove(_ name: String, files: [URL]) throws {
        _ = try object(folio_set_remove(name, paths(files)))
    }

    /// Moves the files of `group` to place `to` among the set's groups.
    public static func setMoveGroup(_ name: String, group: String, to: Int) throws {
        _ = try object(folio_set_move_group(name, group, max(0, to)))
    }

    /// Deletes the set's manifest. The files and their sidecars stay.
    public static func setDelete(_ name: String) throws {
        _ = try object(folio_set_delete(name))
    }

    private static func paths(_ files: [URL]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: files.map(\.path))) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func object(_ ptr: UnsafeMutablePointer<CChar>?) throws -> [String: Any] {
        let text = try take(ptr)
        guard let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw RustError(description: "unexpected result from libfolio")
        }
        return obj
    }

    /// Copies the result out, frees it, and turns `{"error": ...}` into a thrown error.
    private static func take(_ ptr: UnsafeMutablePointer<CChar>?) throws -> String {
        guard let ptr else { throw RustError(description: "libfolio returned null") }
        defer { folio_free(ptr) }
        let text = String(cString: ptr)
        if text.hasPrefix("{\"error\""),
           let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
           let message = obj["error"] as? String {
            throw RustError(description: message)
        }
        return text
    }
}
