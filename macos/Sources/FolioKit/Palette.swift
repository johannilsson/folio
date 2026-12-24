import AppKit

/// The command palette (File ▸ Open Quickly…, ⌘P): one field that finds a file, an annotation of the file on
/// screen, or a menu command by a few of its letters (`FuzzyMatch`), and goes to a line with a colon typed.
/// The window gathers the items; this decides what the field means and which rows it shows, in what order.
public enum Palette {
    public struct Item: Equatable {
        public enum Kind: Int, Equatable, Comparable {
            case file, annotation, command

            public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        }

        public var kind: Kind
        /// What the window does when the row is chosen: a file's id, an annotation's id, a command's place.
        public var id: String
        /// What the row says, and what is searched: for a file, its path, of which `title` is the end.
        public var title: String
        public var searched: String
        /// Said after the title, quieter: a file's folder, a command's menu.
        public var detail: String
        /// A command's keys ("⇧⌘M"), at the end of the row.
        public var keys: String

        public init(
            kind: Kind,
            id: String,
            title: String,
            searched: String? = nil,
            detail: String = "",
            keys: String = ""
        ) {
            self.kind = kind
            self.id = id
            self.title = title
            self.searched = searched ?? title
            self.detail = detail
            self.keys = keys
        }
    }

    /// What the field holds.
    public enum Query: Equatable {
        /// Letters to find; `commandsOnly` after a `>`.
        case search(String, commandsOnly: Bool)
        /// A colon and a line number (`:42`); nil while there is no number yet, or what follows is not one.
        case line(Int?)
    }

    /// What the typed `text` asks for.
    public static func query(_ text: String) -> Query {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(":") {
            let number = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            return .line(number.isEmpty ? nil : Int(number).flatMap { $0 > 0 ? $0 : nil })
        }
        if trimmed.hasPrefix(">") { return .search(String(trimmed.dropFirst()), commandsOnly: true) }
        return .search(trimmed, commandsOnly: false)
    }

    public struct Row: Equatable {
        public var item: Item
        /// Where the letters typed are in `item.title`, as UTF-16 offsets, to mark them.
        public var marks: [Int]
    }

    /// The rows for `text`, best first. Nothing typed: every item, files first, then annotations, then commands,
    /// each in the order given. Typed: what matches, by score; a file or an annotation ahead of a command that
    /// matches as well, then the shorter. A line query has no rows of its own (`lineRow`).
    public static func rows(_ text: String, items: [Item], limit: Int = 50) -> [Row] {
        guard case .search(let letters, let commandsOnly) = query(text) else { return [] }
        let allowed = items.enumerated().filter { !commandsOnly || $0.element.kind == .command }
        if letters.isEmpty {
            return allowed.sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }
                .prefix(limit).map { Row(item: $0.element, marks: []) }
        }
        struct Found {
            let index: Int
            let item: Item
            let match: FuzzyMatch
        }
        let found: [Found] = allowed.compactMap { pair in
            FuzzyMatch.find(letters, in: pair.element.searched, path: pair.element.kind == .file)
                .map { Found(index: pair.offset, item: pair.element, match: $0) }
        }
        let ranked = found.sorted { a, b in
            if a.match.score != b.match.score { return a.match.score > b.match.score }
            if (a.item.kind == .command) != (b.item.kind == .command) { return a.item.kind != .command }
            if a.item.searched.utf16.count != b.item.searched.utf16.count {
                return a.item.searched.utf16.count < b.item.searched.utf16.count
            }
            return a.index < b.index
        }
        return ranked.prefix(limit).map { Row(item: $0.item, marks: titleMarks($0.match.offsets, item: $0.item)) }
    }

    /// The offsets found in what was searched, as offsets into the title, which is its end; those before it
    /// (in a file's folders) are not marked.
    static func titleMarks(_ offsets: [Int], item: Item) -> [Int] {
        let skip = item.searched.utf16.count - item.title.utf16.count
        guard skip >= 0, item.searched.hasSuffix(item.title) else { return [] }
        return offsets.filter { $0 >= skip }.map { $0 - skip }
    }

    // MARK: going to a line

    /// What the palette says for a line query, in place of rows.
    public struct LineRow: Equatable {
        /// "Go to line 42", or why it cannot go anywhere.
        public let title: String
        /// How many lines there are.
        public let detail: String
        /// The line Return goes to; nil when there is none to go to.
        public let target: Int?
    }

    /// The row for the line `line`, as far as it is typed, in a text of `lines` lines.
    public static func lineRow(_ line: Int?, lines: Int) -> LineRow {
        guard let line else { return LineRow(title: "Type a line number", detail: "1 to \(lines)", target: nil) }
        guard line <= lines else {
            return LineRow(title: "Line \(line) isn't in the file", detail: "it has \(lines)", target: nil)
        }
        return LineRow(title: "Go to line \(line)", detail: "of \(lines)", target: line)
    }

    /// How many lines `text` has: a final line break ends the last line, it does not start one.
    public static func lineCount(_ text: String) -> Int {
        let units = Array(text.utf16)
        let breaks = units.filter { $0 == NSString.lineBreak }.count
        return units.last == NSString.lineBreak ? max(breaks, 1) : breaks + 1
    }

    /// Where line `line` (from 1) starts in `text`, as a UTF-16 offset, or nil when the text has fewer lines.
    public static func lineStart(_ line: Int, in text: String) -> Int? {
        guard line >= 1, line <= lineCount(text) else { return nil }
        var seen = 1
        for (offset, unit) in text.utf16.enumerated() where unit == NSString.lineBreak {
            seen += 1
            if seen == line { return offset + 1 }
        }
        return 0
    }

    // MARK: menu commands

    /// One item of the menu bar, as the window reads it when the palette opens.
    public struct MenuEntry: Equatable {
        public var title: String
        /// The menus it is in, outermost first ("View").
        public var menus: [String]
        /// Where it is: the index of each menu down to it, which the window finds it by again.
        public var path: [Int]
        public var action: String?
        public var keyEquivalent: String
        public var modifiers: NSEvent.ModifierFlags
        public var enabled: Bool
        public var hidden: Bool
        public var separator: Bool
        /// It opens a menu of its own, whose items are entries of their own.
        public var submenu: Bool

        public init(
            title: String,
            menus: [String],
            path: [Int],
            action: String?,
            keyEquivalent: String = "",
            modifiers: NSEvent.ModifierFlags = [],
            enabled: Bool = true,
            hidden: Bool = false,
            separator: Bool = false,
            submenu: Bool = false
        ) {
            self.title = title
            self.menus = menus
            self.path = path
            self.action = action
            self.keyEquivalent = keyEquivalent
            self.modifiers = modifiers
            self.enabled = enabled
            self.hidden = hidden
            self.separator = separator
            self.submenu = submenu
        }
    }

    /// What the menus hold that the palette offers: the ones that are on and do something. Left out are
    /// separators, menus themselves (their items are offered), hidden items, what is about the app as a whole
    /// (Hide, Quit, Services), the recent files (the palette lists files itself), the Window menu's windows,
    /// and the palette's own items.
    public static func commands(_ entries: [MenuEntry], own: Set<String> = []) -> [Item] {
        let leftOut: Set<String> = [
            "hide:", "hideOtherApplications:", "unhideAllApplications:", "terminate:",
            "makeKeyAndOrderFront:", "arrangeInFront:",
        ]
        let leftOutMenus: Set<String> = ["Services", "Open Recent"]
        return entries.compactMap { entry in
            guard entry.enabled, !entry.hidden, !entry.separator, !entry.submenu, !entry.title.isEmpty,
                let action = entry.action, !leftOut.contains(action), !own.contains(action),
                entry.menus.allSatisfy({ !leftOutMenus.contains($0) })
            else { return nil }
            return Item(
                kind: .command,
                id: entry.path.map(String.init).joined(separator: "."),
                title: entry.title,
                detail: entry.menus.joined(separator: " ▸ "),
                keys: keys(entry.keyEquivalent, entry.modifiers)
            )
        }
    }

    /// A key equivalent as a menu shows it: "⇧⌘M", "⌥⌘←". An upper-case letter means ⇧.
    public static func keys(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> String {
        guard let first = key.unicodeScalars.first else { return "" }
        var flags = modifiers
        let letter = Character(first)
        if letter.isUppercase { flags.insert(.shift) }
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let named: [Int: String] = [
            NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", NSUpArrowFunctionKey: "↑",
            NSDownArrowFunctionKey: "↓",
            13: "↩", 3: "⌅", 9: "⇥", 8: "⌫", 127: "⌫", NSDeleteFunctionKey: "⌦", 27: "⎋", 32: "Space",
        ]
        return text + (named[Int(first.value)] ?? key.uppercased())
    }
}
