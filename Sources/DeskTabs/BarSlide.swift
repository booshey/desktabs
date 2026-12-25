import AppKit

/// The windows' share of a hiding bar coming into view or leaving, in step with the bar.
struct WindowSlide {
    /// Moves the windows to a fraction of the way, 0 to 1.
    let move: (CGFloat) -> Void
    /// Settles them in their final frames.
    let finish: () -> Void
    /// Where the split picker goes at a fraction of the way, when it is open.
    let pickerFrame: ((CGFloat) -> CGRect)?
}

/// Runs one slide on the main thread. Progress follows the clock, so an app that is slow to move skips steps
/// instead of making the slide longer.
@MainActor
final class BarSlide {
    static let showDuration: TimeInterval = 0.22
    static let hideDuration: TimeInterval = 0.18

    /// How much of the bar is in view, 0 to 1.
    private(set) var shown: CGFloat
    private var timer: Timer?

    /// `step` gets the fraction of this slide that is done and how much of the bar is in view.
    init(from start: CGFloat, showing: Bool, step: @escaping @MainActor (_ done: CGFloat, _ shown: CGFloat) -> Void,
         completion: @escaping @MainActor () -> Void) {
        shown = start
        let end: CGFloat = showing ? 1 : 0
        let duration = showing ? Self.showDuration : Self.hideDuration
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / duration)
                let done = CGFloat(t * t * (3 - 2 * t))
                self.shown = start + (end - start) * done
                step(done, self.shown)
                guard t >= 1, self.timer != nil else { return }
                self.stop()
                completion()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}
