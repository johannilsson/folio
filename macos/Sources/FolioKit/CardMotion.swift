import Foundation

/// How the cards and the marks in the text move when annotations come and go: what changed between two
/// readings of a file's annotations, and what each change looks like a given time after it started.
///
/// Each change is told in beats rather than all at once: a new card's room opens before the card fades
/// into it; a card that goes fades before its room closes. What moves settles like a spring (fast, then
/// slowing, no overshoot); what appears eases out; what leaves eases in, quickly. With Reduce Motion
/// nothing moves: things fade, briefly.
public enum CardMotion {
    // MARK: timings (seconds) and distances (points)

    /// A new card's room opening, a card growing for a reply or for its reply field.
    public static let open: TimeInterval = 0.34
    /// A new card fades in once its room has started opening.
    public static let fadeInDelay: TimeInterval = 0.07
    /// A new card fading in.
    public static let fadeIn: TimeInterval = 0.26
    /// How far a new card settles down into place while it fades in.
    public static let settle: CGFloat = 6
    /// A card that goes fading out.
    public static let fadeOut: TimeInterval = 0.2
    /// How far aside a card that goes drifts while it fades out.
    public static let drift: CGFloat = 8
    /// The room of a card that goes starts closing once the card has started fading.
    public static let closeDelay: TimeInterval = 0.12
    /// The room of a card that goes closing.
    public static let close: TimeInterval = 0.3
    /// The check of an accepted card being drawn.
    public static let check: TimeInterval = 0.24
    /// How long an accepted card shows its check before it goes.
    public static let acceptHold: TimeInterval = 0.5
    /// A new reply fades in a moment after its card starts to grow.
    public static let replyDelay: TimeInterval = 0.08
    /// A new reply fading in.
    public static let replyFade: TimeInterval = 0.28
    /// How far a new reply rises into place while it fades in.
    public static let replyRise: CGFloat = 4
    /// A new highlight painting across its words.
    public static let ink: TimeInterval = 0.34
    /// A new highlight glowing and settling, once it is painted.
    public static let glow: TimeInterval = 0.8
    /// A highlight under the mouse or in focus strengthens, or goes back.
    public static let emphasis: TimeInterval = 0.12
    /// Cards that move to another place (the text changed, an annotation lost its place) glide there.
    public static let glide: TimeInterval = 0.38
    /// The card that opens next to the text, and the dot on an unseen card, fading.
    public static let pop: TimeInterval = 0.18
    /// How far the card that opens next to the text moves into place while it fades in.
    public static let popDrift: CGFloat = 4
    /// With Reduce Motion, every change is a fade this long.
    public static let reducedFade: TimeInterval = 0.15

    /// The most a window's motion clock moves on in the first frame after a motion starts.
    public static let firstStep: TimeInterval = 1.0 / 30
    /// How far a window's motion clock moves on in a frame that took `elapsed` seconds. The first frame after
    /// a motion starts (`starting`) moves on at most `firstStep`: what starts a motion is often followed by
    /// work that keeps the window from drawing, and the motion waits for it rather than being a third done
    /// before it is seen. After that the clock keeps real time, so a slow frame does not slow the motion down.
    public static func clockStep(elapsed: TimeInterval, starting: Bool) -> TimeInterval {
        let elapsed = max(0, elapsed)
        return starting ? min(elapsed, firstStep) : elapsed
    }

    // MARK: curves

    /// How far along `t` is through `duration`, 0 to 1 (a delay before it starts: `t` below `delay`).
    public static func progress(_ t: TimeInterval, delay: TimeInterval = 0, duration: TimeInterval) -> Double {
        guard duration > 0 else { return t >= delay ? 1 : 0 }
        return min(1, max(0, (t - delay) / duration))
    }

    /// Fast, then slowing: for what appears.
    public static func easeOut(_ p: Double) -> Double {
        let p = min(1, max(0, p))
        return 1 - pow(1 - p, 3)
    }

    /// Slow, then fast: for what leaves.
    public static func easeIn(_ p: Double) -> Double {
        let p = min(1, max(0, p))
        return p * p
    }

    /// Eased in and out: for what changes in place.
    public static func easeInOut(_ p: Double) -> Double {
        let p = min(1, max(0, p))
        return p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
    }

    /// A critically damped spring from 0 to 1, scaled to arrive exactly at `p` = 1: it moves off quickly
    /// and settles gently, without overshooting. For what moves and what opens.
    public static func spring(_ p: Double) -> Double {
        let p = min(1, max(0, p))
        let omega = 7.0
        func x(_ p: Double) -> Double { 1 - (1 + omega * p) * exp(-omega * p) }
        return x(p) / x(1)
    }

    // MARK: what each change looks like

    /// What a new card looks like at one moment.
    public struct Arrival: Equatable {
        /// How much of its room is open, 0 to 1.
        public var room: Double
        /// How opaque it is.
        public var alpha: Double
        /// How far from its place it is drawn: above it when negative.
        public var offset: CGFloat

        /// A new card with `room` of its room open.
        public init(room: Double, alpha: Double, offset: CGFloat) {
            self.room = room
            self.alpha = alpha
            self.offset = offset
        }
    }

    /// A new card at `t` after it came.
    public static func arrival(_ t: TimeInterval, reduced: Bool = false) -> Arrival {
        if reduced { return Arrival(room: 1, alpha: easeOut(progress(t, duration: reducedFade)), offset: 0) }
        let fade = easeOut(progress(t, delay: fadeInDelay, duration: fadeIn))
        return Arrival(room: spring(progress(t, duration: open)), alpha: fade, offset: -settle * CGFloat(1 - fade))
    }

    /// How long a new card moves.
    public static func arrivalLength(reduced: Bool = false) -> TimeInterval {
        reduced ? reducedFade : max(open, fadeInDelay + fadeIn)
    }

    /// What a card that went looks like at one moment.
    public struct Departure: Equatable {
        /// How far its check is drawn, 0 to 1; only an accepted card has one.
        public var check: Double
        /// How opaque it is.
        public var alpha: Double
        /// How far aside it has drifted.
        public var drift: CGFloat
        /// How much of its room is left, 1 to 0.
        public var room: Double
    }

    /// A card that went, at `t` after it did.
    public static func departure(_ t: TimeInterval, accepted: Bool, reduced: Bool = false) -> Departure {
        let hold = accepted ? acceptHold : 0
        let checked = accepted ? easeOut(progress(t, duration: reduced ? 0 : check)) : 0
        if reduced {
            let fade = progress(t, delay: hold, duration: reducedFade)
            return Departure(check: checked, alpha: 1 - fade, drift: 0, room: fade < 1 ? 1 : 0)
        }
        // It fades steadily (eased in, it would hold and then drop out) while it drifts off, gathering speed.
        let fading = progress(t, delay: hold, duration: fadeOut)
        let closing = spring(progress(t, delay: hold + closeDelay, duration: close))
        return Departure(
            check: checked,
            alpha: 1 - easeOut(fading),
            drift: drift * CGFloat(easeIn(fading)),
            room: 1 - closing
        )
    }

    /// How long a card that went is still drawn.
    public static func departureLength(accepted: Bool, reduced: Bool = false) -> TimeInterval {
        (accepted ? acceptHold : 0) + (reduced ? reducedFade : closeDelay + close)
    }

    /// A card changing height (a reply came, its reply field opened or closed): how far it is from its
    /// old height to its new one, 0 to 1.
    public static func growth(_ t: TimeInterval, reduced: Bool = false) -> Double {
        reduced ? 1 : spring(progress(t, duration: open))
    }

    /// A new reply at `t` after it came: how opaque it is and how far below its place it is drawn.
    public static func reply(_ t: TimeInterval, reduced: Bool = false) -> (alpha: Double, rise: CGFloat) {
        if reduced { return (easeOut(progress(t, duration: reducedFade)), 0) }
        let fade = easeOut(progress(t, delay: replyDelay, duration: replyFade))
        return (fade, replyRise * CGFloat(1 - fade))
    }

    /// How long a new reply moves.
    public static func replyLength(reduced: Bool = false) -> TimeInterval {
        reduced ? reducedFade : max(open, replyDelay + replyFade)
    }

    /// A new highlight at `t` after it came: how much of its words it covers (0 to 1) and how strong it is
    /// drawn (1 being its usual strength). It paints across, then glows to about half again and settles.
    public static func inked(_ t: TimeInterval, reduced: Bool = false) -> (covered: Double, strength: Double) {
        if reduced { return (1, easeOut(progress(t, duration: reducedFade))) }
        let covered = easeOut(progress(t, duration: ink))
        let glowing = progress(t, delay: ink, duration: glow)
        return (covered, 1 + 0.6 * (1 - easeInOut(glowing)))
    }

    /// How long a new highlight moves.
    public static func inkLength(reduced: Bool = false) -> TimeInterval {
        reduced ? reducedFade : ink + glow
    }

    /// How much of the way from where a card was to where it is now it still has to go: 1 to 0.
    public static func gliding(_ t: TimeInterval, reduced: Bool = false) -> Double {
        reduced ? 0 : 1 - spring(progress(t, duration: glide))
    }

    // MARK: what changed

    /// How an annotation left the pending ones.
    public enum Outcome: Equatable {
        case accepted, rejected, dismissed
        /// Taken out of the sidecar (an undone add, an agent removing it).
        case gone
    }

    /// What changed between two readings of one file's annotations.
    public struct Changes: Equatable {
        /// Pending now, and not before.
        public var added: Set<String> = []
        /// Pending before, and not now, with how each left.
        public var removed: [String: Outcome] = [:]
        /// Pending before and now, with more replies now: how many entries (the annotation and its
        /// replies) the card had before, so the ones after that are new.
        public var replied: [String: Int] = [:]

        public init(added: Set<String> = [], removed: [String: Outcome] = [:], replied: [String: Int] = [:]) {
            self.added = added
            self.removed = removed
            self.replied = replied
        }

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty && replied.isEmpty }
    }

    /// What changed from `old` to `new`, every annotation of the file (resolved ones too, which say how
    /// one left).
    public static func changes(from old: [Annotation], to new: [Annotation]) -> Changes {
        let before = old.pending.byID
        let after = new.pending.byID
        let all = new.byID
        var changes = Changes()
        for id in after.keys where before[id] == nil { changes.added.insert(id) }
        for id in before.keys where after[id] == nil {
            let outcome: Outcome
            switch all[id]?.resolvedAs {
            case "accepted": outcome = .accepted
            case "dismissed": outcome = .dismissed
            case _ where all[id] == nil: outcome = .gone
            default: outcome = .rejected
            }
            changes.removed[id] = outcome
        }
        for (id, annotation) in after {
            guard let earlier = before[id] else { continue }
            let was = earlier.replies?.count ?? 0
            if (annotation.replies?.count ?? 0) > was { changes.replied[id] = 1 + was }
        }
        return changes
    }

    /// The annotations with something new from someone else (an agent): new ones not written here, and
    /// those with a new reply not written here. Their cards get a dot until the reader looks at them.
    public static func unseen(_ changes: Changes, in annotations: [Annotation]) -> Set<String> {
        let byID = annotations.byID
        var unseen: Set<String> = []
        for id in changes.added where byID[id].map({ $0.source != "local" }) == true { unseen.insert(id) }
        for (id, entries) in changes.replied {
            let replies = byID[id]?.replies ?? []
            if replies.dropFirst(max(0, entries - 1)).contains(where: { $0.source != "local" }) { unseen.insert(id) }
        }
        return unseen
    }

    /// The annotations that lost their place in the text: placed before, not now, and still pending. One
    /// being accepted is not lost: the text it changed can arrive before the sidecar that says it is resolved.
    public static func lostAnchors(
        before: Set<String>,
        after: Set<String>,
        pending: Set<String>,
        accepting: Set<String>
    ) -> Set<String> {
        before.subtracting(after).intersection(pending).subtracting(accepting)
    }

    /// The annotations that keep their last place when a report of the text leaves them out: those whose words went a
    /// moment ago (`suspects`), and those being accepted, whose cards go from where they are. Only while they are
    /// pending.
    public static func keepingPlace(
        suspects: Set<String>,
        accepting: Set<String>,
        pending: Set<String>
    ) -> Set<String> {
        suspects.union(accepting).intersection(pending)
    }

    /// Where an accepted suggestion left its mark in the file: its card goes from under the row this is in.
    public struct AcceptedPlace: Equatable {
        /// The character in the file (UTF-16): the last one put in, or where the words taken out were.
        public let character: Int
        /// Which shown character to take when the preview leaves this one out (a bold mark, a line break): the one
        /// before it, or the one after.
        public let snapsBack: Bool
    }

    /// The place of an accepted `kind` at `from` in `markdown`, the file after the accept; nil for one that leaves the
    /// text as it was (a highlight), whose row is still the row it had.
    public static func acceptedPlace(
        _ kind: AnnotationKind,
        from: Int,
        replacement: String?,
        in markdown: String
    ) -> AcceptedPlace? {
        guard [.replace, .insert, .delete].contains(kind) else { return nil }
        // Line breaks that end the new text are not in the row it ends in.
        var new = Substring(kind == .delete ? "" : replacement ?? "")
        while new.last?.isWhitespace == true { new.removeLast() }
        if !new.isEmpty { return AcceptedPlace(character: from + new.utf16.count - 1, snapsBack: true) }
        // Words taken out: with none left after them on their line, the text before them is nearest.
        let text = markdown as NSString
        let at = min(max(0, from), text.length)
        let line = text.lineRange(for: NSRange(location: at, length: 0))
        let rest = text.substring(with: NSRange(location: at, length: line.upperBound - at))
        return AcceptedPlace(character: at, snapsBack: rest.allSatisfy(\.isWhitespace))
    }

    /// How long an annotation whose words went keeps its last place before it is lost (`confirmedLost`): the
    /// document polls every 0.3 s, and an agent's `folio accept` writes the text before the sidecar.
    public static let lostGrace: TimeInterval = 0.7

    /// The annotations whose words went (`ids`, `lostAnchors`) that, after `lostGrace`, really lost their
    /// place: still suspected, still pending (one accepted in time is resolved by now), and still not
    /// reported in the text (their words came back).
    public static func confirmedLost(
        ids: Set<String>,
        suspects: Set<String>,
        pending: Set<String>,
        reported: Set<String>
    ) -> Set<String> {
        ids.intersection(suspects).intersection(pending).subtracting(reported)
    }

    /// Whether a report of where the annotations are only moved the ones already placed, so the cards need
    /// placing again but not updating: it came while they were being placed (the room left for inline cards
    /// moves the text), their places were known, and none came, went or lost its place.
    public static func onlyMoved(before: Set<String>, after: Set<String>, lost: Set<String>, known: Bool, placing: Bool)
        -> Bool
    {
        placing && known && lost.isEmpty && before == after
    }

    /// What the toast says when annotations lost their place in the text.
    public static func lostMessage(_ count: Int) -> String {
        count == 1
            ? "An annotation is no longer found in the document"
            : "\(count) annotations are no longer found in the document"
    }
}
