import FolioKit
import Testing

@Suite struct LineChangesTests {
    let committed = "one\ntwo\nthree\nfour\nfive\n"

    @Test func theSameTextHasNoChanges() {
        let changes = LineChanges(committed: committed, now: committed)
        #expect(changes.changes.isEmpty)
        #expect(changes.lineCount == 6)
    }

    @Test func aNewLineIsAdded() {
        let changes = LineChanges(committed: committed, now: "one\ntwo\nnew\nthree\nfour\nfive\n")
        #expect(changes.changes == [LineChange(lines: 2..<3, committed: 2..<2)])
        #expect(changes.changes.first?.kind == .added)
        #expect(changes.change(onLine: 2)?.kind == .added)
        #expect(changes.change(onLine: 1) == nil)
    }

    @Test func anEditedLineIsChanged() {
        let changes = LineChanges(committed: committed, now: "one\ntwo\nTHREE\nfour\nfive\n")
        #expect(changes.changes == [LineChange(lines: 2..<3, committed: 2..<3)])
        #expect(changes.change(onLine: 2)?.kind == .changed)
    }

    @Test func aLineTakenOutIsADeletionBeforeTheLineAfterIt() {
        let changes = LineChanges(committed: committed, now: "one\ntwo\nfour\nfive\n")
        #expect(changes.changes == [LineChange(lines: 2..<2, committed: 2..<3)])
        #expect(changes.changes.first?.kind == .deleted)
        #expect(changes.deleted(before: 2))
        #expect(!changes.deleted(before: 1))
        // A deletion marks no line itself.
        #expect(changes.change(onLine: 2) == nil)
    }

    @Test func linesTakenOutAtTheEndAreBeforeTheEnd() {
        let changes = LineChanges(committed: "one\ntwo\nthree", now: "one")
        #expect(changes.changes == [LineChange(lines: 1..<1, committed: 1..<3)])
        #expect(changes.deleted(before: 1))
        // Gone to: the last line there is.
        #expect(changes.line(of: changes.changes[0]) == 0)
    }

    @Test func runsAreFoundApartInOrder() {
        let now = "zero\none\ntwo\nTHREE\nfour\n"
        let changes = LineChanges(committed: committed, now: now)
        #expect(changes.changes.map(\.kind) == [.added, .changed, .deleted])
        #expect(changes.changes.map(\.lines) == [0..<1, 3..<4, 5..<5])
    }

    @Test func editsWithOnlyBlankLinesBetweenThemAreOneChange() {
        let old = "# Title\n\nFirst.\n\nSecond.\n\nThird.\n\nFourth.\n"
        // Three paragraphs rewritten, the blank lines between them untouched: one run.
        let changes = LineChanges(
            committed: old,
            now: "# Title\n\nFirst, new.\n\nSecond, new.\n\nThird, new.\n\nFourth.\n"
        )
        #expect(changes.changes == [LineChange(lines: 2..<7, committed: 2..<7)])
        // A line of text between them keeps them apart.
        let apart = LineChanges(committed: old, now: "# Title\n\nFirst, new.\n\nSecond.\n\nThird, new.\n\nFourth.\n")
        #expect(apart.changes.map(\.lines) == [2..<3, 6..<7])
        // A paragraph taken out next to one that changed is one run too.
        let mixed = LineChanges(committed: old, now: "# Title\n\nFirst.\n\nThird, new.\n\nFourth.\n")
        #expect(mixed.changes.count == 1)
    }

    @Test func aRepeatedLineIsMatchedToOneOfItsCopies() {
        let changes = LineChanges(committed: "a\nb\na\nb\n", now: "a\nb\nb\n")
        #expect(changes.changes.count == 1)
        #expect(changes.changes.first?.kind == .deleted)
    }

    @Test func aTextWithNothingAlikeIsOneChange() {
        #expect(LineChanges(committed: "", now: "a\nb").changes == [LineChange(lines: 0..<2, committed: 0..<1)])
        #expect(LineChanges(committed: "a\nb", now: "x\ny").changes == [LineChange(lines: 0..<2, committed: 0..<2)])
    }

    @Test func aLongRewriteStaysFast() {
        let old = (0..<3000).map { "old \($0)" }.joined(separator: "\n")
        let new = (0..<3000).map { "new \($0)" }.joined(separator: "\n")
        let changes = LineChanges(committed: old, now: new)
        #expect(changes.changes == [LineChange(lines: 0..<3000, committed: 0..<3000)])
    }

    @Test func nextAndPreviousGoRound() {
        let changes = LineChanges(committed: committed, now: "zero\none\ntwo\nTHREE\nfour\n")
        #expect(changes.next(after: 0).map(changes.line(of:)) == 3)
        #expect(changes.next(after: 3).map(changes.line(of:)) == 5)
        // Past the last, round to the first.
        #expect(changes.next(after: 5).map(changes.line(of:)) == 0)
        #expect(changes.previous(before: 3).map(changes.line(of:)) == 0)
        #expect(changes.previous(before: 0).map(changes.line(of:)) == 5)
        #expect(LineChanges.empty.next(after: 0) == nil)
    }

    @Test func gitIsFoundWithoutTheStandIn() {
        #expect(GitBinary.find { $0 == "/usr/local/bin/git" } == "/usr/local/bin/git")
        #expect(GitBinary.find { _ in false } == nil)
        #expect(!GitBinary.candidates.contains("/usr/bin/git"))
    }
}
