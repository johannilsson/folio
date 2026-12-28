import FolioKit
import Foundation
import Testing

@Suite struct CardMotionTests {
    /// An annotation as the sidecar has it: `resolvedAs` nil while it is pending, `replies` replies (the
    /// last of them from `lastReply`), written by `source`.
    func annotation(
        _ id: String,
        resolvedAs: String? = nil,
        replies: Int = 0,
        source: String = "agent",
        lastReply: String = "local"
    ) throws -> Annotation {
        let thread = (0..<replies).map { index in
            let from = index == replies - 1 ? lastReply : "local"
            return
                #"{"id": "r\#(index)", "author": "me", "source": "\#(from)", "body": "ok", "created": "2026-12-01T08:00:00Z"}"#
        }
        let resolved = resolvedAs.map { #""resolved": true, "resolved_as": "\#($0)""# } ?? #""resolved": false"#
        let json = """
            {"version": 1, "annotations": [{"id": "\(id)", "kind": "comment", "source": "\(source)", "author": "claude",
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
        let new = [
            try annotation("a", resolvedAs: "accepted"), try annotation("b", resolvedAs: "rejected"),
            try annotation("c", resolvedAs: "dismissed"),
        ]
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
        #expect(
            CardMotion.changes(from: [try annotation("a", replies: 1)], to: [try annotation("a", replies: 1)]).isEmpty
        )
        // A reply taken away (an undone reply) is not a new one.
        #expect(
            CardMotion.changes(from: [try annotation("a", replies: 2)], to: [try annotation("a", replies: 1)]).isEmpty
        )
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

    @Test func anAnnotationBeingAcceptedKeepsItsPlace() {
        // Its words are gone from the text and it is still pending: its card stays where it was, as a suspect's does.
        let kept = CardMotion.keepingPlace(suspects: ["b", "c"], accepting: ["a"], pending: ["a", "b"])
        #expect(kept == ["a", "b"])
    }

    @Test func onlyAnAcceptThatChangesTheTextHasANewPlace() {
        // A highlight keeps the row it had: the one its words end in, not the one they start in.
        #expect(CardMotion.acceptedPlace(.highlight, from: 0, replacement: nil, in: "One\n\nTwo\n") == nil)
        #expect(CardMotion.acceptedPlace(.comment, from: 0, replacement: nil, in: "One\n\nTwo\n") == nil)
    }

    /// Accepting `replacement` for `target` in the text below, or putting it in after `target`: the paragraph of the
    /// preview that the card goes from under.
    @Test(arguments: [
        (AnnotationKind.replace, "foo.", "bar.", "First para bar."),
        (.replace, "foo.", "**foo.**", "First para foo."),
        (.replace, "foo.", "`bar`", "First para bar"),
        (.replace, "foo.", "[bar](http://x.y)", "First para bar"),
        (.replace, "foo.", "bar.\n", "First para bar."),
        (.replace, "foo.", "bar.\n\nMore.", "More."),
        (.delete, " foo.", "", "First para"),
        (.delete, "para ", "", "First foo."),
        (.delete, "Second ", "", "one here."),
        (.delete, "Second one here.", "", "First para foo."),
        (.delete, "Third.", "", "one here."),
        (.insert, "First para foo.\n\n", "New para.\n\n", "New para."),
        (.insert, "First para foo.", "\n\nNew para.", "New para."),
    ])
    @MainActor
    func theCardOfAnAcceptedSuggestionGoesFromTheRowOfItsWords(
        kind: AnnotationKind,
        target: String,
        replacement: String,
        row expected: String
    ) throws {
        let file = "First para foo.\n\nSecond one here.\n\nThird.\n" as NSString
        var range = file.range(of: target)
        if kind == .insert { range = NSRange(location: range.upperBound, length: 0) }
        let accepted = file.replacingCharacters(in: range, with: replacement)
        let place = try #require(
            CardMotion.acceptedPlace(kind, from: range.location, replacement: replacement, in: accepted)
        )
        let preview = PreviewBuilder.build(accepted, plantUML: false)
        let shown = try #require(preview.displayLocation(of: place))
        let text = preview.text.string as NSString
        let row = text.substring(with: text.paragraphRange(for: NSRange(location: shown, length: 0)))
        #expect(row.contains(expected))
    }

    @Test func anAnnotationAcceptedInTimeIsNotLost() {
        // The sidecar saying it is resolved came before the grace ended: it is no longer pending.
        let lost = CardMotion.confirmedLost(ids: ["a", "b"], suspects: ["a", "b"], pending: ["b"], reported: [])
        #expect(lost == ["b"])
    }

    @Test func anAnnotationWhoseWordsCameBackIsNotLost() {
        // The words were back in the text before the grace ended (an undo, an edit put back).
        let lost = CardMotion.confirmedLost(
            ids: ["a", "b"],
            suspects: ["a", "b"],
            pending: ["a", "b"],
            reported: ["a"]
        )
        #expect(lost == ["b"])
    }

    @Test func anAnnotationStillPendingAndMissingIsLost() {
        let lost = CardMotion.confirmedLost(ids: ["a"], suspects: ["a"], pending: ["a"], reported: ["c"])
        #expect(lost == ["a"])
    }

    @Test func onlyTheSuspectsStillWaitingCanBeLost() {
        // "b" was already settled by an earlier grace (no longer a suspect).
        let lost = CardMotion.confirmedLost(ids: ["a", "b"], suspects: ["a"], pending: ["a", "b"], reported: [])
        #expect(lost == ["a"])
    }

    @Test func anAnnotationWhoseOwnGraceIsStillRunningIsNotLost() {
        // The words of "b" went after those of "a": the end of the grace of "a" says nothing about "b".
        let lost = CardMotion.confirmedLost(ids: ["a"], suspects: ["a", "b"], pending: ["a", "b"], reported: [])
        #expect(lost == ["a"])
    }

    @Test func theRoomForInlineCardsOnlyMovesThem() {
        // The room moved the text while the cards were being placed: the same annotations, somewhere else.
        #expect(CardMotion.onlyMoved(before: ["a", "b"], after: ["a", "b"], lost: [], known: true, placing: true))
    }

    @Test func aReportThatChangedMoreUpdatesTheCards() {
        // Not while placing (the text changed on its own), one new, one gone, one lost, or the first report.
        #expect(!CardMotion.onlyMoved(before: ["a", "b"], after: ["a", "b"], lost: [], known: true, placing: false))
        #expect(!CardMotion.onlyMoved(before: ["a"], after: ["a", "b"], lost: [], known: true, placing: true))
        #expect(!CardMotion.onlyMoved(before: ["a", "b"], after: ["a"], lost: [], known: true, placing: true))
        #expect(!CardMotion.onlyMoved(before: ["a", "b"], after: ["a", "b"], lost: ["b"], known: true, placing: true))
        #expect(!CardMotion.onlyMoved(before: [], after: ["a"], lost: [], known: false, placing: true))
    }

    @Test func theLostMessageCounts() {
        #expect(CardMotion.lostMessage(1) == "An annotation is no longer found in the document")
        #expect(CardMotion.lostMessage(3) == "3 annotations are no longer found in the document")
    }

    @Test func whatAnAgentWroteIsUnseen() throws {
        let old = [try annotation("a", replies: 1), try annotation("b", replies: 1)]
        let new = [
            try annotation("a", replies: 2, lastReply: "agent"), try annotation("b", replies: 2),
            try annotation("c"), try annotation("d", source: "local"),
        ]
        // c is an agent's new annotation, a has an agent's reply; b's reply and d were written here.
        #expect(CardMotion.unseen(CardMotion.changes(from: old, to: new), in: new) == ["a", "c"])
    }

    @Test func curvesStartAndEndInPlace() {
        for curve in [CardMotion.easeOut, CardMotion.easeIn, CardMotion.easeInOut, CardMotion.spring] {
            #expect(abs(curve(0)) < 0.0001)
            #expect(abs(curve(1) - 1) < 0.0001)
            #expect(curve(0.5) > 0 && curve(0.5) < 1)
        }
        // What moves goes off quickly and does not overshoot.
        #expect(CardMotion.spring(0.25) > 0.5)
        #expect(stride(from: 0.0, through: 1, by: 0.01).allSatisfy { CardMotion.spring($0) <= 1.0001 })
    }

    @Test func progressWaitsForItsDelay() {
        #expect(CardMotion.progress(0.05, delay: 0.1, duration: 0.2) == 0)
        #expect(CardMotion.progress(0.2, delay: 0.1, duration: 0.2) == 0.5)
        #expect(CardMotion.progress(5, delay: 0.1, duration: 0.2) == 1)
    }

    @Test func aNewCardsRoomOpensBeforeItFadesIn() {
        let start = CardMotion.arrival(0)
        #expect(start.room == 0 && start.alpha == 0 && start.offset == -CardMotion.settle)
        // Its room is already opening while the card is still clear.
        let early = CardMotion.arrival(CardMotion.fadeInDelay)
        #expect(early.room > 0.2 && early.alpha == 0)
        let end = CardMotion.arrival(CardMotion.arrivalLength())
        #expect(end == CardMotion.Arrival(room: 1, alpha: 1, offset: 0))
    }

    @Test func aCardThatGoesFadesBeforeItsRoomCloses() {
        let fading = CardMotion.departure(CardMotion.fadeOut / 2, accepted: false)
        #expect(fading.alpha < 1 && fading.room == 1 && fading.check == 0)
        let end = CardMotion.departure(CardMotion.departureLength(accepted: false), accepted: false)
        #expect(end.alpha == 0 && end.room == 0 && end.drift == CardMotion.drift)
    }

    @Test func anAcceptedCardShowsItsCheckBeforeItGoes() {
        let holding = CardMotion.departure(CardMotion.check, accepted: true)
        #expect(holding.check == 1 && holding.alpha == 1 && holding.room == 1)
        let end = CardMotion.departure(CardMotion.departureLength(accepted: true), accepted: true)
        #expect(end.alpha == 0 && end.room == 0)
    }

    @Test func aNewReplyRisesIntoPlace() {
        #expect(CardMotion.reply(0) == (0, CardMotion.replyRise))
        #expect(CardMotion.reply(CardMotion.replyLength()) == (1, 0))
    }

    @Test func aNewHighlightPaintsAcrossThenSettles() {
        #expect(CardMotion.inked(0) == (0, 1.6))
        let painted = CardMotion.inked(CardMotion.ink)
        #expect(painted.covered == 1 && abs(painted.strength - 1.6) < 0.0001)
        #expect(CardMotion.inked(CardMotion.inkLength()) == (1, 1))
    }

    @Test func withReduceMotionNothingMovesItOnlyFades() {
        let arriving = CardMotion.arrival(CardMotion.reducedFade / 2, reduced: true)
        #expect(arriving.room == 1 && arriving.offset == 0 && arriving.alpha > 0 && arriving.alpha < 1)
        let leaving = CardMotion.departure(CardMotion.reducedFade / 2, accepted: false, reduced: true)
        #expect(leaving.room == 1 && leaving.drift == 0 && leaving.alpha > 0 && leaving.alpha < 1)
        #expect(CardMotion.departure(CardMotion.reducedFade, accepted: false, reduced: true).room == 0)
        #expect(CardMotion.growth(0, reduced: true) == 1)
        #expect(CardMotion.gliding(0, reduced: true) == 0)
        #expect(CardMotion.inked(0, reduced: true).covered == 1)
    }

    @Test func aCardGlidesToItsNewPlace() {
        #expect(CardMotion.gliding(0) == 1)
        #expect(CardMotion.gliding(CardMotion.glide) == 0)
    }

    @Test func theClockKeepsRealTimeOnceAMotionIsUnderway() {
        #expect(CardMotion.clockStep(elapsed: 0.1, starting: false) == 0.1)
        #expect(CardMotion.clockStep(elapsed: 1.0 / 60, starting: false) == 1.0 / 60)
    }

    @Test func theFirstFrameOfAMotionMovesOnAtMostAThirtiethOfASecond() {
        #expect(CardMotion.clockStep(elapsed: 0.5, starting: true) == CardMotion.firstStep)
        #expect(CardMotion.clockStep(elapsed: 0.01, starting: true) == 0.01)
        #expect(CardMotion.clockStep(elapsed: -1, starting: false) == 0)
    }
}
