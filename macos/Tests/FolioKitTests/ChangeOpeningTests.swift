import Foundation
import FolioKit
import Testing

@Suite struct ChangeOpeningTests {
    static let beats = [ChangeOpening.room, ChangeOpening.words, ChangeOpening.strike, ChangeOpening.added]

    @Test func everyBeatStartsAtNothingAndEndsAtAll() {
        for beat in Self.beats {
            #expect(beat(0) == 0)
            #expect(abs(beat(ChangeOpening.length) - 1) < 1e-9)
        }
    }

    @Test func theBeatsFollowOneAnother() {
        // The old words come into view first, with the strike not yet drawn and the new words still plain.
        #expect(ChangeOpening.words(0.1) > 0)
        #expect(ChangeOpening.strike(0.1) == 0)
        // They can be read before the strike is through them, and the strike has begun before the new words change.
        #expect(ChangeOpening.words(0.25) > ChangeOpening.strike(0.25))
        #expect(ChangeOpening.strike(0.15) > 0)
        #expect(ChangeOpening.added(0.15) == 0)
        // All of it is over well within half a second: a longer wait for the green reads as a fault.
        #expect(ChangeOpening.length <= 0.5)
    }

    @Test func noBeatGoesBackwards() {
        var last = [Double](repeating: 0, count: Self.beats.count)
        for step in 0...70 {
            let t = ChangeOpening.length * Double(step) / 70
            let now = Self.beats.map { $0(t) }
            #expect(zip(now, last).allSatisfy { $0 >= $1 - 1e-9 })
            last = now
        }
    }
}
