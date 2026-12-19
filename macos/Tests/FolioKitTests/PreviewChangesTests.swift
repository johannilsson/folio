import Foundation
import FolioKit
import Testing

@Suite struct PreviewChangesTests {
    let committed = "# Title\n\nFirst paragraph.\n\nSecond paragraph.\n"

    private func shown(_ now: String) -> (PreviewChanges, NSString) {
        let preview = PreviewBuilder.build(now, plantUML: false)
        let changes = PreviewChanges(LineChanges(committed: committed, now: now), markdown: now, preview: preview)
        return (changes, preview.text.string as NSString)
    }

    @Test func noChangesShowNothing() {
        #expect(shown(committed).0 == .none)
    }

    @Test func aChangedParagraphIsItsRenderedText() {
        let (changes, text) = shown("# Title\n\nFirst paragraph, edited.\n\nSecond paragraph.\n")
        #expect(changes.runs.count == 1)
        #expect(changes.runs[0].kind == .changed)
        #expect(text.substring(with: changes.runs[0].range) == "First paragraph, edited.")
    }

    @Test func aChangedHeadingLeavesOutItsMarker() {
        let (changes, text) = shown("# New title\n\nFirst paragraph.\n\nSecond paragraph.\n")
        #expect(text.substring(with: changes.runs[0].range) == "New title")
    }

    @Test func anAddedParagraphIsAdded() {
        let (changes, text) = shown("# Title\n\nFirst paragraph.\n\nNew one.\n\nSecond paragraph.\n")
        let added = changes.runs.filter { $0.kind == .added }
        #expect(added.count == 1)
        #expect(text.substring(with: added[0].range).contains("New one."))
    }

    @Test func aDeletedParagraphIsAPointBeforeTheTextAfterIt() {
        let (changes, text) = shown("# Title\n\nSecond paragraph.\n")
        let deleted = changes.runs.filter { $0.kind == .deleted }
        #expect(deleted.count == 1)
        #expect(deleted[0].range.length == 0)
        #expect(text.substring(from: deleted[0].range.location).hasPrefix("Second paragraph."))
    }

    @Test func nextAndPreviousGoRound() {
        let (changes, _) = shown("# New title\n\nFirst paragraph.\n\nSecond paragraph, edited.\n")
        #expect(changes.runs.count == 2)
        let first = changes.runs[0], second = changes.runs[1]
        #expect(changes.next(after: first.range.location) == second)
        #expect(changes.next(after: second.range.location) == first)
        #expect(changes.previous(before: first.range.location) == second)
        #expect(changes.previous(before: second.range.location) == first)
    }
}
