import Foundation

/// What a change that opens in place does, in beats, as functions of the time since it was tapped: the old words
/// come into view where they are, the strike inks through them, and last the new words take their green, so that it
/// reads as one thing replacing another. Whole lines taken out also have room opening for them, which settles first.
/// The curves are `CardMotion`'s. With Reduce Motion nothing moves and the callers do not ask.
public enum ChangeOpening {
    /// When the last beat has ended.
    public static let length: TimeInterval = 0.4

    /// How far the room for HEAD's whole lines has opened, 0 to 1: it settles like a spring, as a card's room does.
    public static func room(_ t: TimeInterval) -> Double {
        CardMotion.spring(CardMotion.progress(t, duration: CardMotion.open))
    }

    /// How visible HEAD's old words are, 0 to 1.
    public static func words(_ t: TimeInterval) -> Double {
        CardMotion.easeOut(CardMotion.progress(t, delay: 0.03, duration: 0.15))
    }

    /// How strongly the red strike through them is drawn, 0 to 1: it inks in once they can be read.
    public static func strike(_ t: TimeInterval) -> Double {
        CardMotion.easeInOut(CardMotion.progress(t, delay: 0.12, duration: 0.2))
    }

    /// How far the new words have taken their green, 0 to 1: after the strike has begun to land.
    public static func added(_ t: TimeInterval) -> Double {
        CardMotion.easeInOut(CardMotion.progress(t, delay: 0.2, duration: 0.15))
    }
}
