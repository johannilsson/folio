import Foundation

/// How the cards and the marks in the text move when annotations come and go: what changed between two
/// readings of a file's annotations, and the curves the changes are drawn with.
public enum CardMotion {
    /// How long a card takes to open into place or close up, and its highlight to fade out.
    public static let duration: TimeInterval = 0.25
    /// How long a new highlight takes to light up and settle.
    public static let arrivalDuration: TimeInterval = 0.8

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
        let before = Dictionary(old.pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let all = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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

    /// The annotations that lost their place in the text: placed before, not now, and still pending. One
    /// being accepted is not lost: the text it changed can arrive before the sidecar that says it is resolved.
    public static func lostAnchors(before: Set<String>, after: Set<String>, pending: Set<String>, accepting: Set<String>) -> Set<String> {
        before.subtracting(after).intersection(pending).subtracting(accepting)
    }

    /// What the toast says when annotations lost their place in the text.
    public static func lostMessage(_ count: Int) -> String {
        count == 1 ? "An annotation is no longer found in the document" : "\(count) annotations are no longer found in the document"
    }

    /// How far along a change started at `start` is at `now`, over `duration`: 0 to 1.
    public static func progress(since start: Date, now: Date, duration: TimeInterval = duration) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, now.timeIntervalSince(start) / duration))
    }

    /// Eased in and out, like the pane's slide: `t` from 0 to 1.
    public static func eased(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    /// How strong a new highlight is drawn, `t` from 0 to 1 of `arrivalDuration`, 1 being its usual
    /// strength: it lights up to nearly twice that in the first quarter, then settles.
    public static func arrival(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        let peak = 1.8, rise = 0.25
        if t < rise { return peak * eased(t / rise) }
        return peak - (peak - 1) * eased((t - rise) / (1 - rise))
    }
}
