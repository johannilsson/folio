import Foundation
import Testing

@testable import FolioKit

/// The bridge to libfolio: what the library answers is read whole, against the real library.
/// Serialized, as the config folder is the process's.
@Suite(.serialized) final class RustTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "folio-rust-tests-\(UUID().uuidString)"
    )

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("FOLIO_CONFIG_DIR", folder.appendingPathComponent("config").path, 1)
        setenv("FOLIO_SKILL_HOME", folder.path, 1)
    }

    deinit {
        unsetenv("FOLIO_CONFIG_DIR")
        unsetenv("FOLIO_SKILL_HOME")
        try? FileManager.default.removeItem(at: folder)
    }

    /// Where a file is, however its path is written (`/var` is a link on a Mac).
    private func real(_ file: URL) -> String {
        file.resolvingSymlinksInPath().path
    }

    private func write(_ name: String, _ text: String = "# A page\n") throws -> URL {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    @Test func aSetIsReadWithItsFilesFoldersAndTags() throws {
        let note = try write("notes/a.md")
        let page = try write("wiki/research/b.md")
        try Rust.setAdd("demo", files: [note])
        #expect(try Rust.setNames() == ["demo"])

        // The CLI adds folders; the app only reads them.
        let manifest = try Rust.setLoad("demo").manifest
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        object["folders"] = [["id": "wiki", "path": folder.appendingPathComponent("wiki").path]]
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)

        let set = try Rust.setLoad("demo")
        #expect(set.name == "demo")
        #expect(set.files.map { real($0.path) } == [real(note)])
        #expect(set.files.first?.sidecar.lastPathComponent == "a.md.folio")
        #expect(set.files.first?.worktree == false)
        #expect(set.tags == OpenTag.defaults)
        let wiki = try #require(set.folders.first)
        #expect(wiki.name == "wiki")
        #expect(wiki.files.map(\.name) == ["research/b.md"])
        #expect(set.allFiles.map { real($0.path) } == [real(note), real(page)])
        #expect(try Rust.scanFolder(wiki.path.path).map { real(URL(fileURLWithPath: $0)) } == [real(page)])

        // A folder whose files are known is not walked.
        #expect(try Rust.setLoad("demo", known: [wiki.path.path: []]).folders.first?.files.isEmpty == true)

        try Rust.setDelete("demo")
        #expect(try Rust.setNames().isEmpty)
    }

    @Test func aFailureIsTheLibrarysOwnWords() throws {
        let missing = #expect(throws: RustError.self) { try Rust.setRemove("none", files: [folder]) }
        #expect(missing?.description.isEmpty == false)
        let item = #expect(throws: RustError.self) { try Rust.tickItem(in: "Text\n", line: 1) }
        #expect(item?.description == "line 1 is not an open task item")
    }

    @Test func theSkillAndTheSnippetsAreRead() throws {
        #expect(try Rust.skillStatus().state == .missing)
        #expect(try Rust.installSkill().state == .current)

        let snippets = try Rust.mcpSnippets(executable: "/Applications/Folio.app/Contents/MacOS/Folio")
        #expect(snippets.contains { $0.name == "Claude Code" && $0.client == nil })
        #expect(snippets.contains { $0.client == "claude" && $0.config != nil })
    }

    @Test func anEditGivesTheNewSidecarAndWhatItMade() throws {
        let empty = #"{"version":1,"annotations":[]}"#
        let added = try Rust.edit(
            sidecarJSON: empty,
            edit: .addComment(contextBefore: "The ", target: "words", comment: "Which?")
        )
        let id = try #require(added.id)
        let comment = try #require(try Sidecar.parse(added.sidecar).pending.first)
        #expect(comment.id == id && comment.comment == "Which?" && comment.author == "me" && comment.source == "local")

        let replied = try Rust.edit(sidecarJSON: added.sidecar, edit: .reply(id: id, body: "These."))
        #expect(try Sidecar.parse(replied.sidecar).pending.first?.replies?.map(\.body) == ["These."])
        let edited = try Rust.edit(sidecarJSON: added.sidecar, edit: .editComment(id: id, comment: "Why?"))
        #expect(try Sidecar.parse(edited.sidecar).pending.first?.comment == "Why?")
        let resolved = try Rust.edit(sidecarJSON: added.sidecar, edit: .resolve(id: id))
        #expect(try Sidecar.parse(resolved.sidecar).pending.isEmpty)
        let removed = try Rust.edit(sidecarJSON: added.sidecar, edit: .remove(id: id))
        #expect(try Sidecar.parse(removed.sidecar).annotations.isEmpty)

        let marked = try Rust.edit(sidecarJSON: empty, edit: .markReviewed(contextBefore: "The ", target: nil))
        let mark = try #require(try Sidecar.parse(marked.sidecar).annotations.first)
        #expect(mark.kind == .reviewed && mark.resolved && mark.target == nil)
    }

    @Test func anAcceptedSuggestionPatchesTheText() throws {
        let sidecar = #"""
            {"version":1,"annotations":[{"id":"a","kind":"replace","source":"agent","author":"claude","context_before":"The ",
            "target":"old","replacement":"new","created":"2026-01-01T00:00:00Z","resolved":false}]}
            """#
        let accepted = try Rust.accept(doc: "The old words.\n", sidecarJSON: sidecar, id: "a")
        #expect(accepted.doc == "The new words.\n")
        #expect(try Sidecar.parse(accepted.sidecar).pending.isEmpty)
        // With the words there twice, nothing says which are meant.
        #expect(throws: RustError.self) {
            try Rust.accept(doc: "The old words.\n\nThe old words.\n", sidecarJSON: sidecar, id: "a")
        }
    }

    @Test func anAnchorSaysWhenItFitsSeveralPlaces() throws {
        let anchor = Rust.Anchor(id: "a", contextBefore: "The ", target: "old")
        let once = try Rust.anchor([anchor], in: "The old words.\n")["a"]
        #expect(once == Rust.Place(range: NSRange(location: 4, length: 3), isAmbiguous: false))
        let twice = try Rust.anchor([anchor], in: "The old words.\n\nThe old words.\n")["a"]
        #expect(twice == Rust.Place(range: NSRange(location: 4, length: 3), isAmbiguous: true))
        #expect(try Rust.anchor([anchor], in: "Something else.\n").isEmpty)
    }
}
