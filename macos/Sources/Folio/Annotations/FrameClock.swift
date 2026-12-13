import AppKit
import FolioKit
import QuartzCore

/// A window's clock for what moves (cards coming and going, marks in the text): it ticks with the display
/// while anything is moving and stops when nothing is. Within a frame the time stands still, so everything
/// laid out in it is drawn at the same moment, and layout that runs again within the frame (as the inline
/// room does, until the text stops moving) finds the same sizes and settles.
///
/// In the first frame after a motion starts it moves on at most 1/30 s (`CardMotion.clockStep`): what starts
/// a motion is often followed by work that keeps the window from drawing (the text read and anchored again),
/// and a clock that kept real time would have the motion a third done before its first frame is seen. After
/// that it keeps real time, so a slow frame never draws the motion out. It ticks at most 60 times a second.
@MainActor
final class FrameClock: NSObject {
    /// The time of this frame, in seconds; what starts moving starts at it (`run`).
    var now: TimeInterval { frame }
    private var frame: TimeInterval = CACurrentMediaTime()
    /// The real time of the last frame.
    private var lastTick: TimeInterval = 0
    /// A motion started since the last frame: the next one moves on by at most `CardMotion.firstStep`.
    private var starting = false
    private var steps: [ObjectIdentifier: () -> Bool] = [:]
    private weak var view: NSView?
    private var link: AnyObject?
    private var timer: Timer?

    /// `view` is the one whose display the clock follows.
    init(view: NSView) {
        self.view = view
    }

    /// Runs `step` every frame, after this one, until it returns false. One step per `owner`: running
    /// again replaces it. Returns the time of this frame, when what is starting starts.
    @discardableResult
    func run(_ owner: AnyObject, _ step: @escaping () -> Bool) -> TimeInterval {
        if steps.isEmpty {
            frame = CACurrentMediaTime()
            lastTick = frame
        }
        steps[ObjectIdentifier(owner)] = step
        starting = true
        start()
        return frame
    }

    /// Stops what `owner` runs.
    func stop(_ owner: AnyObject) {
        steps[ObjectIdentifier(owner)] = nil
        if steps.isEmpty { pause() }
    }

    private func start() {
        guard link == nil, timer == nil else { return }
        if #available(macOS 14.0, *), let view {
            let link = view.displayLink(target: self, selector: #selector(tick))
            // A ProMotion display would tick at 120 Hz; the motion looks the same at 60, for half the work.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func pause() {
        if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
        link = nil
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() {
        let real = CACurrentMediaTime()
        frame += CardMotion.clockStep(elapsed: real - lastTick, starting: starting)
        lastTick = real
        starting = false
        for (key, step) in steps where !step() {
            steps[key] = nil
        }
        if steps.isEmpty { pause() }
    }
}
