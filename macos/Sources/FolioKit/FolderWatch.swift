import Foundation

/// Keeping a set folder's markdown files current from what the file system says changed under it, instead of
/// walking the folder again: what each change means. A walk costs what the folder holds (in a checkout, mostly
/// build output); following changes costs what changed.
public enum FolderWatch {
    /// One change the file system reported, at a path under the folder as the set names it (`local`).
    public struct Event: Equatable {
        public var path: String
        public var isFolder: Bool
        /// Created, removed or renamed: its place changed, not only what is in it.
        public var moved: Bool
        /// The file system lost track of what happened under `path` (it dropped events, or the folder itself
        /// moved): walk it again.
        public var lost: Bool

        public init(path: String, isFolder: Bool = false, moved: Bool = false, lost: Bool = false) {
            self.path = path
            self.isFolder = isFolder
            self.moved = moved
            self.lost = lost
        }
    }

    /// The markdown files of `folder` after `events`, from `files` before them, and the folders under it to walk
    /// again (their files then replaced, `replacing`). A markdown file is there if `isFile` says so now; a folder
    /// that came, went or moved is walked again, as what is in it came, went or moved with it; anything else
    /// (the files a build writes) changes nothing. What a walk skips (names starting with ".", `node_modules`)
    /// is skipped here too.
    public static func apply(_ events: [Event], to files: Set<String>, folder: String, isFile: (String) -> Bool)
        -> (files: Set<String>, rescan: Set<String>)
    {
        var files = files
        var rescan: Set<String> = []
        for event in events {
            guard let relative = relative(event.path, in: folder) else {
                if event.lost { rescan.insert(folder) }
                continue
            }
            if event.lost {
                rescan.insert(event.path)
                continue
            }
            guard !relative.contains(where: skipped) else { continue }
            if event.isFolder {
                if event.moved { rescan.insert(event.path) }
                continue
            }
            guard isMarkdown(event.path) else { continue }
            if isFile(event.path) { files.insert(event.path) } else { files.remove(event.path) }
        }
        // A folder walked again covers the folders in it.
        let outermost = rescan.filter { path in !rescan.contains { $0 != path && path.hasPrefix($0 + "/") } }
        return (files, outermost)
    }

    /// `files` with those under `subfolder` (walked again) replaced by `found`, what the walk found there.
    public static func replacing(_ subfolder: String, with found: [String], in files: Set<String>) -> Set<String> {
        files.filter { $0 != subfolder && !$0.hasPrefix(subfolder + "/") }.union(found)
    }

    /// `path`, as the file system reports it under `realFolder` (the folder's real path: FSEvents gives
    /// /private/tmp/… for a folder the set names /tmp/…), as a path under `folder`; nil when it is not under it.
    public static func local(_ path: String, realFolder: String, folder: String) -> String? {
        if path == realFolder { return folder }
        guard path.hasPrefix(realFolder + "/") else { return nil }
        return folder + path.dropFirst(realFolder.count)
    }

    /// The names of the folders from `folder` down to `path`, and its own; nil when it is not under `folder`.
    private static func relative(_ path: String, in folder: String) -> [Substring]? {
        if path == folder { return [] }
        guard path.hasPrefix(folder + "/") else { return nil }
        return path.dropFirst(folder.count + 1).split(separator: "/")
    }

    /// Skipped, as by the walk (`set::scan_folder`).
    private static func skipped(_ name: Substring) -> Bool { name.hasPrefix(".") || name == "node_modules" }

    private static func isMarkdown(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }
}
