import Foundation
import FolioKit
import Testing

@Suite struct CardMotionTests {
    /// An annotation as the sidecar has it: `resolvedAs` nil while it is pending, and `replies` replies.
    func annotation(_ id: String, resolvedAs: String? = nil, replies: Int = 0) throws -> Annotation {
        let thread = (0..<replies).map { #"{"id": "r\#($0)", "author": "me", "source": "local", "body": "ok", "created": "2026-12-01T08:00:00Z"}"# }
        let resolved = resolvedAs.map { #""resolved": true, "resolved_as": "\#($0)""# } ?? #""resolved": false"#
        let json = """
        {"version": 1, "annotations": [{"id": "\(id)", "kind": "comment", "source": "agent", "author": "claude",
          "context_before": "", "target": "word", "comment": "note", "created": "2026-12-01T08:00:00Z",
          \(resolved), "replies": [\(thread.joined(separator: ","))]}]}
        """
        return try #require(Sidecar.parse(json).annotations.first)
    }

    @Test func anAnnotationThatIsNewIsAdded() throws {
        let changes = CardMotion.changes(from: [try annotation("a")], to: [try annotation("a"), try annotation("b")])
        #expect(changes == CardMotion.Changes(added: ["b"]))
    }

    @Test func aResolvedAnnotationIsRemovedWithHowItLeft() throws {
        let old = [try annotation("a"), try annotation("b"), try annotation("c")]
        let new = [try annotation("a", resolvedAs: "accepted"), try annotation("b", resolvedAs: "rejected"), try annotation("c", resolvedAs: "dismissed")]
        #expect(CardMotion.changes(from: old, to: new).removed == ["a": .accepted, "b": .rejected, "c": .dismissed])
    }

    @Test func anAnnotationTakenOutOfTheFileIsGone() throws {
        #expect(CardMotion.changes(from: [try annotation("a")], to: []).removed == ["a": .gone])
    }

    @Test func aResolvedAnnotationBroughtBackIsAdded() throws {
        let changes = CardMotion.changes(from: [try annotation("a", resolvedAs: "rejected")], to: [try annotation("a")])
        #expect(changes.added == ["a"])
        #expect(changes.removed.isEmpty)
    }

    @Test func aReplySaysHowManyEntriesTheCardHadBefore() throws {
        let changes = CardMotion.changes(from: [try annotation("a", replies: 1)], to: [try annotation("a", replies: 2)])
        #expect(changes == CardMotion.Changes(replied: ["a": 2]))
    }

    @Test func nothingChangedIsEmpty() throws {
        #expect(CardMotion.changes(from: [try annotation("a", replies: 1)], to: [try annotation("a", replies: 1)]).isEmpty)
        // A reply taken away (an undone reply) is not a new one.
        #expect(CardMotion.changes(from: [try annotation("a", replies: 2)], to: [try annotation("a", replies: 1)]).isEmpty)
    }

    @Test func anAnnotationLosesItsPlaceOnlyWhileItIsPending() {
        let lost = CardMotion.lostAnchors(before: ["a", "b", "c"], after: ["a"], pending: ["a", "b"], accepting: [])
        #expect(lost == ["b"])
    }

    @Test func anAnnotationBeingAcceptedDoesNotLoseItsPlace() {
        // The accepted text has arrived, the sidecar saying it is resolved not yet.
        let lost = CardMotion.lostAnchors(before: ["a", "b"], after: [], pending: ["a", "b"], accepting: ["a"])
        #expect(lost == ["b"])
    }

    @Test func theLostMessageCounts() {
        #expect(CardMotion.lostMessage(1) == "An annotation is no longer found in the document")
        #expect(CardMotion.lostMessage(3) == "3 annotations are no longer found in the document")
    }

    @Test func progressRunsFromZeroToOne() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        #expect(CardMotion.progress(since: start, now: start.addingTimeInterval(-1), duration: 0.5) == 0)
        #expect(CardMotion.progress(since: start, now: start.addingTimeInterval(0.25), duration: 0.5) == 0.5)
        #expect(CardMotion.progress(since: start, now: start.addingTimeInterval(2), duration: 0.5) == 1)
    }

    @Test func easingStartsAndEndsInPlace() {
        #expect(CardMotion.eased(0) == 0)
        #expect(CardMotion.eased(0.5) == 0.5)
        #expect(CardMotion.eased(1) == 1)
    }

    @Test func aNewHighlightLightsUpThenSettles() {
        #expect(CardMotion.arrival(0) == 0)
        #expect(abs(CardMotion.arrival(0.25) - 1.8) < 0.0001)
        #expect(CardMotion.arrival(0.6) > 1 && CardMotion.arrival(0.6) < 1.8)
        #expect(abs(CardMotion.arrival(1) - 1) < 0.0001)
    }
}
