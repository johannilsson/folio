import AppKit
import FolioKit
import Testing

@Suite struct FuzzyMatchTests {
    @Test func theLettersAreFoundInOrderNotNecessarilyTogether() {
        #expect(FuzzyMatch.find("grsw", in: "Greeter.swift")?.offsets == [0, 1, 8, 9])
        #expect(FuzzyMatch.find("tc", in: "Toggle Comments")?.offsets == [0, 7])
        #expect(FuzzyMatch.find("sg", in: "Toggle Comments") == nil)
        #expect(FuzzyMatch.find("zq", in: "Toggle Comments") == nil)
    }

    @Test func caseAndSpacesInTheQueryDoNotMatter() {
        #expect(FuzzyMatch.find("SHOW c", in: "show comments") != nil)
    }

    @Test func lettersThatBeginWordsWinOverLettersInside() throws {
        let starts = try #require(FuzzyMatch.find("sc", in: "Show Comments"))
        #expect(starts.offsets == [0, 5])
        // "sc" inside "describe" scores less than at two word starts.
        let inside = try #require(FuzzyMatch.find("sc", in: "describe"))
        #expect(inside.score < starts.score)
    }

    @Test func lettersTogetherWinOverLettersApart() throws {
        let together = try #require(FuzzyMatch.find("com", in: "Comments"))
        let apart = try #require(FuzzyMatch.find("com", in: "Collapse Them"))
        #expect(together.score > apart.score)
    }

    @Test func inAPathTheFileNameWinsOverItsFolders() throws {
        let name = try #require(FuzzyMatch.find("spec", in: "notes/spec.md", path: true))
        let folder = try #require(FuzzyMatch.find("spec", in: "spec/notes.md", path: true))
        #expect(name.score > folder.score)
        #expect(name.offsets == [6, 7, 8, 9])
    }

    @Test func offsetsAreUTF16() {
        #expect(FuzzyMatch.find("b", in: "🍷 b")?.offsets == [3])
    }
}

@Suite struct PaletteTests {
    let items: [Palette.Item] = [
        .init(kind: .command, id: "4.1", title: "Show Comments", detail: "View", keys: "⇧⌘M"),
        .init(kind: .file, id: "a", title: "spec.md", searched: "docs/spec.md", detail: "docs"),
        .init(kind: .annotation, id: "c1", title: "\"cellar\" → \"cave\"", detail: "replace"),
        .init(kind: .file, id: "b", title: "notes.md", searched: "wiki/notes.md", detail: "wiki"),
    ]

    @Test func theFieldIsReadAsLettersCommandsOrALine() {
        #expect(Palette.query("spec") == .search("spec", commandsOnly: false))
        #expect(Palette.query(">show") == .search("show", commandsOnly: true))
        #expect(Palette.query(":42") == .line(42))
        #expect(Palette.query(":") == .line(nil))
        #expect(Palette.query(":x") == .line(nil))
        #expect(Palette.query(":0") == .line(nil))
    }

    @Test func nothingTypedListsFilesThenAnnotationsThenCommands() {
        let rows = Palette.rows("", items: items)
        #expect(rows.map(\.item.id) == ["a", "b", "c1", "4.1"])
        #expect(rows.flatMap(\.marks).isEmpty)
    }

    @Test func typedLettersFindWhatMatchesBestFirst() {
        #expect(Palette.rows("notes", items: items).map(\.item.id) == ["b"])
        #expect(Palette.rows("cave", items: items).map(\.item.id) == ["c1"])
    }

    @Test func aGreaterThanSignKeepsToCommands() {
        #expect(Palette.rows(">s", items: items).map(\.item.id) == ["4.1"])
    }

    @Test func aFileAheadOfACommandThatMatchesAsWell() {
        let same: [Palette.Item] = [
            .init(kind: .command, id: "cmd", title: "notes"),
            .init(kind: .file, id: "file", title: "notes"),
        ]
        #expect(Palette.rows("notes", items: same).map(\.item.id) == ["file", "cmd"])
    }

    @Test func aFileMarksTheLettersInItsNameOnly() {
        // The d is in the folder, "spec" in the name: only those are in the title.
        let row = Palette.rows("dspec", items: items).first
        #expect(row?.item.id == "a")
        #expect(row?.marks == [0, 1, 2, 3])
    }

    @Test func aLineQueryHasNoRowsOfItsOwn() {
        #expect(Palette.rows(":3", items: items).isEmpty)
        let three = Palette.lineRow(3, lines: 10)
        #expect(three.title == "Go to line 3" && three.detail == "of 10" && three.target == 3)
        #expect(Palette.lineRow(30, lines: 10).target == nil)
        #expect(Palette.lineRow(nil, lines: 10).target == nil)
    }

    @Test func linesAreCountedAndFound() {
        let text = "one\ntwo\nthree\n"
        #expect(Palette.lineCount(text) == 3)
        #expect(Palette.lineCount("one\ntwo") == 2)
        #expect(Palette.lineCount("") == 1)
        #expect(Palette.lineStart(1, in: text) == 0)
        #expect(Palette.lineStart(3, in: text) == 8)
        #expect(Palette.lineStart(4, in: text) == nil)
    }

    @Test func theMenusGiveTheCommandsThatAreOnAndDoSomething() {
        let entries: [Palette.MenuEntry] = [
            .init(
                title: "Hide Folio",
                menus: ["Folio"],
                path: [0, 4],
                action: "hide:",
                keyEquivalent: "h",
                modifiers: .command
            ),
            .init(
                title: "Settings…",
                menus: ["Folio"],
                path: [0, 2],
                action: "showSettings:",
                keyEquivalent: ",",
                modifiers: .command
            ),
            .init(title: "", menus: ["View"], path: [4, 3], action: nil, separator: true),
            .init(
                title: "Show Comments",
                menus: ["View"],
                path: [4, 4],
                action: "toggleComments:",
                keyEquivalent: "m",
                modifiers: [.command, .shift]
            ),
            .init(title: "Show Sidebar", menus: ["View"], path: [4, 0], action: "toggleSidebar:", enabled: false),
            .init(title: "Open Recent", menus: ["File"], path: [1, 1], action: "submenuAction:", submenu: true),
            .init(title: "spec.md", menus: ["File", "Open Recent"], path: [1, 1, 0], action: "openRecent:"),
            .init(title: "spec.md — Folio", menus: ["Window"], path: [7, 5], action: "makeKeyAndOrderFront:"),
            .init(
                title: "Open Quickly…",
                menus: ["File"],
                path: [1, 2],
                action: "showPalette:",
                keyEquivalent: "p",
                modifiers: .command
            ),
        ]
        let commands = Palette.commands(entries, own: ["showPalette:"])
        #expect(commands.map(\.title) == ["Settings…", "Show Comments"])
        #expect(commands.last?.id == "4.4")
        #expect(commands.last?.detail == "View")
        #expect(commands.last?.keys == "⇧⌘M")
    }

    @Test func keysAreWrittenAsTheMenuWritesThem() {
        #expect(Palette.keys("M", .command) == "⇧⌘M")
        let left = String(utf16CodeUnits: [unichar(NSLeftArrowFunctionKey)], count: 1)
        #expect(Palette.keys(left, [.command, .option]) == "⌥⌘←")
        #expect(Palette.keys("", .command).isEmpty)
    }
}
