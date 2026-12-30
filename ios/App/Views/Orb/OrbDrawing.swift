import os
import QuartzCore
import simd

/// Moves the orb and draws it on a thread of its own: whatever the app does, the orb goes on, and
/// the app never waits for the screen.
final class OrbDrawing: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    /// The one thread of all the orbs.
    private static let thread: RunLoop = {
        let isReady = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var loop: RunLoop!
        let thread = Thread {
            loop = .current
            // Without a source, a run loop ends at once.
            loop.add(Port(), forMode: .default)
            isReady.signal()
            while true { loop.run(mode: .default, before: .distantFuture) }
        }
        thread.name = "t3voice.orb"
        thread.qualityOfService = .userInteractive
        thread.start()
        isReady.wait()
        return loop
    }()

    private struct State {
        var motion = OrbMotion()
        var matter = OrbMatter.silk
        var isDark = true
        var runs = false
        /// How far the ball had turned at the last tick.
        var ticked: Float = 0
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// A thread passed under the finger, or the ball drew itself for the first time.
    private let onTick, onReady: @MainActor @Sendable () -> Void

    // Only on the thread of the orbs.
    private let link: CAMetalDisplayLink
    private let lean = PhoneLean()
    private var lastFrame: CFTimeInterval?
    private var shown: OrbMatter?

    init(
        layer: CAMetalLayer,
        onTick: @escaping @MainActor @Sendable () -> Void,
        onReady: @escaping @MainActor @Sendable () -> Void
    ) {
        link = CAMetalDisplayLink(metalLayer: layer)
        (self.onTick, self.onReady) = (onTick, onReady)
        super.init()
        link.delegate = self
        link.isPaused = true
        Self.thread.perform { [link] in link.add(to: .current, forMode: .default) }
    }

    /// Moves or reads the ball, between two frames.
    func with<Result>(_ change: (inout OrbMotion) -> Result) -> Result {
        state.withLockUnchecked { change(&$0.motion) }
    }

    func show(_ matter: OrbMatter, isDark: Bool) {
        state.withLockUnchecked { ($0.matter, $0.isDark) = (matter, isDark) }
    }

    func run(_ runs: Bool) {
        // At once: iOS refuses what an app draws in the background, and the link stops a little later.
        state.withLockUnchecked { $0.runs = runs }
        Self.thread.perform { [self] in
            link.isPaused = !runs
            // After a pause, the orb goes on from where it was.
            lastFrame = nil
            if runs { lean.start() } else { lean.stop() }
        }
    }

    func stop() {
        Self.thread.perform { [link, lean] in
            link.invalidate()
            lean.stop()
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let size = Float(update.drawable.texture.width), time = update.targetPresentationTimestamp
        let seconds = Float(min(time - (lastFrame ?? time), 0.05)), tilt = lean.now()
        lastFrame = time
        let (runs, motion, matter, ticks) = state.withLockUnchecked { state in
            state.motion.tilt = tilt
            state.motion.advance(seconds, size: SIMD2(size, size), dark: state.isDark)
            let ticks = state.motion.turns - state.ticked > 0.42
            if ticks { state.ticked = state.motion.turns }
            return (state.runs, state.motion, state.matter, ticks)
        }
        guard runs else { return }
        if ticks { DispatchQueue.main.async { [onTick] in onTick() } }
        // A calm orb needs few frames; a voice or a finger gets all the screen can show.
        let looks = matter == .character && !motion.character.isStill
        let pace = looks && motion.pace == .calm ? .awake : motion.pace
        let isSlow = motion.isCalm || size <= 360 && pace == .calm
        let rate = pace.rawValue * (isSlow ? 0.5 : 1)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 60), maximum: rate, preferred: rate)
        // Until the new one is ready, the orb stays what it was.
        if OrbRenderer.isReady(matter) {
            if shown == nil { DispatchQueue.main.async { [onReady] in onReady() } }
            shown = matter
        }
        // Nothing else empties the pool of this thread.
        if let shown { autoreleasepool { OrbRenderer.draw(motion, as: shown, in: update.drawable) } }
    }
}
