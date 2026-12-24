import Foundation

/// The marks drawn over a text, as runs: a range of characters and how it looks, drawn in order, so a later
/// run is drawn over an earlier one where they overlap. When the marks move (a new one painting across its
/// words, one fading, one under the mouse strengthening) only the characters whose runs changed are drawn again.
public enum MarkRuns {
    /// Characters drawn one way.
    public struct Run<Look: Hashable>: Hashable {
        public var range: NSRange
        public var look: Look

        public init(range: NSRange, look: Look) {
            self.range = range
            self.look = look
        }
    }

    /// Where the text drawn with `old` has to be drawn again to look as drawn with `new`: the ranges of the
    /// runs that went and of those that came, joined where they overlap or touch, in order. A run both have
    /// is drawn the same unless the runs both have are in another order: then everything either draws.
    public static func changed<Look: Hashable>(from old: [Run<Look>], to new: [Run<Look>]) -> [NSRange] {
        var available: [Run<Look>: Int] = [:]
        for run in old { available[run, default: 0] += 1 }
        var matched: [Run<Look>: Int] = [:]
        var came: [NSRange] = []
        var keptNew: [Run<Look>] = []
        for run in new {
            if let count = available[run], count > 0 {
                available[run] = count - 1
                matched[run, default: 0] += 1
                keptNew.append(run)
            } else {
                came.append(run.range)
            }
        }
        var went: [NSRange] = []
        var keptOld: [Run<Look>] = []
        for run in old {
            if let count = matched[run], count > 0 {
                matched[run] = count - 1
                keptOld.append(run)
            } else {
                went.append(run.range)
            }
        }
        guard keptOld == keptNew else { return joined(old.map(\.range) + new.map(\.range)) }
        return joined(went + came)
    }

    /// `ranges` without the empty ones, joined where they overlap or touch, in order.
    static func joined(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.filter({ $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
            if let last = result.last, range.location <= last.upperBound {
                result[result.count - 1] = NSRange(
                    location: last.location,
                    length: max(last.upperBound, range.upperBound) - last.location
                )
            } else {
                result.append(range)
            }
        }
        return result
    }
}
