import MetalKit
import SwiftUI

/// The orb, drawn by the GPU for as long as it is on screen. It reads the voices itself at each
/// frame, so SwiftUI has nothing to do while it moves.
struct OrbView: UIViewRepresentable {
    /// How far threads and light go around the ball, in radiuses: `margin` in Orb.metal.
    static let margin: CGFloat = 2.4

    var mood: OrbMood
    var matter = OrbMatter.silk
    var acting = false
    /// The threads that turn around it, and how many more have no place there.
    var threads: [OrbThread] = []
    var others = 0
    /// It holds its threads wound, to leave the middle of the screen.
    var holdsThreads = false
    /// The last message that left the orb or came to it: a new one flies once.
    var flight: OrbFlight?
    var isHidden = false
    var isCalm = false
    var vibrates = true
    var levels: @MainActor () -> VoiceLevels = { VoiceLevels() }
    /// Nil when the orb is only there to be seen.
    var onTap: (@MainActor () -> Void)?
    /// A finger touches the orb, or leaves it.
    var onHold: @MainActor (Bool) -> Void = { _ in }
    /// A tap on one of the threads around it.
    var onOpen: @MainActor (String) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func makeUIView(context: Context) -> OrbLayerView { OrbLayerView() }

    func updateUIView(_ view: OrbLayerView, context: Context) {
        view.matter = matter
        view.motion.mood = mood
        view.motion.acting = acting
        view.motion.threads = threads
        view.motion.holdsThreads = holdsThreads
        view.motion.reduceMotion = reduceMotion
        view.motion.isCalm = isCalm
        view.others = others
        view.flight = flight
        view.dark = colorScheme == .dark
        view.levels = levels
        view.onTap = onTap
        view.onHold = onHold
        view.onOpen = onOpen
        view.vibrates = vibrates
        view.isPaused = scenePhase == .background || isHidden
    }

    static func dismantleUIView(_ view: OrbLayerView, coordinator: ()) {
        view.isPaused = true
    }
}

final class OrbLayerView: UIView {
    var motion = OrbMotion()
    var matter = OrbMatter.silk
    var dark = true
    var levels: @MainActor () -> VoiceLevels = { VoiceLevels() }
    var onTap: (@MainActor () -> Void)?
    var onHold: @MainActor (Bool) -> Void = { _ in }
    var onOpen: @MainActor (String) -> Void = { _ in }
    var vibrates = true
    var others = 0 {
        didSet { if others != oldValue { rest.text = "+\(others)" } }
    }
    var flight: OrbFlight? {
        didSet { if let flight, flight != oldValue { motion.fly(flight) } }
    }

    override static var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private let lean = PhoneLean()
    private let haptics = UIImpactFeedbackGenerator(style: .soft)
    /// The number of the threads that have no place around the ball.
    private let rest = UILabel()
    /// Where the finger pressed, on which thread, where it was last, and how far the ball had turned
    /// at the last tick.
    private var pressed = CGPoint.zero
    private var pressedThread: String?
    private var last = CGPoint.zero
    private var ticked: Float = 0

    var isPaused = false {
        didSet { if isPaused != oldValue { runOrPause() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        metalLayer.device = OrbRenderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        rest.font = .preferredFont(forTextStyle: .headline)
        rest.textColor = UIColor(Color.inkSoft)
        rest.textAlignment = .center
        addSubview(rest)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = window.map { _ in
            let link = CADisplayLink(target: self, selector: #selector(drawFrame(_:)))
            link.add(to: .main, forMode: .common)
            return link
        }
        runOrPause()
    }

    private func runOrPause() {
        let runs = window != nil && !isPaused
        link?.isPaused = !runs
        // After a pause, the orb goes on from where it was.
        lastFrame = nil
        if runs { lean.start() } else { lean.stop() }
    }

    @objc private func drawFrame(_ link: CADisplayLink) {
        guard bounds.width > 1 else { return }
        // A calm orb needs few frames; a voice or a finger gets all the screen can show.
        let isDocked = bounds.width <= 200, isSlow = motion.isCalm || isDocked && motion.pace == .calm
        let rate = motion.pace.rawValue * (isSlow ? 0.5 : 1)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 60), maximum: rate, preferred: rate)
        resizeDrawable()
        let seconds = min(link.targetTimestamp - (lastFrame ?? link.timestamp), 0.05)
        lastFrame = link.targetTimestamp
        motion.levels = levels()
        motion.tilt = lean.now()
        motion.advance(
            Float(seconds),
            size: SIMD2(Float(metalLayer.drawableSize.width), Float(metalLayer.drawableSize.height)),
            dark: dark
        )
        placeRest()
        if motion.turns - ticked > 0.42 {
            ticked = motion.turns
            // The threads pass under the finger, then more and more softly as the ball slows down.
            vibrate(min(0.7, 0.16 + 0.07 * CGFloat(simd_length(motion.turning))))
        }
        guard let drawable = metalLayer.nextDrawable() else { return }
        OrbRenderer.draw(motion, as: matter, in: drawable)
    }

    /// Three sizes, so that a moving orb does not ask for new buffers at each frame. A large orb
    /// has two pixels per point: its threads are thick enough, and it costs half the work.
    private func resizeDrawable() {
        let side = bounds.width * (bounds.width > 200 ? 2 : traitCollection.displayScale)
        let step = [360, 720].first { side <= $0 } ?? side.rounded()
        if metalLayer.drawableSize.width != step { metalLayer.drawableSize = CGSize(width: step, height: step) }
    }

    private func placeRest() {
        rest.isHidden = others == 0 || motion.holdsThreads
        guard !rest.isHidden else { return }
        let place = OrbMotion.restPlace
        rest.sizeToFit()
        rest.center = CGPoint(x: bounds.midX + CGFloat(place.x) * radius, y: bounds.midY - CGFloat(place.y) * radius)
    }

    // MARK: Touch

    private var radius: CGFloat { bounds.width / 2 / OrbView.margin }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard onTap != nil else { return false }
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= max(radius, 24) * 1.08 || thread(at: point) != nil
    }

    private func thread(at point: CGPoint) -> String? {
        motion.knot(at: place(point), within: Float(24 / radius))?.id
    }

    private func vibrate(_ intensity: CGFloat) {
        if vibrates { haptics.impactOccurred(intensity: intensity) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self) else { return }
        pressedThread = thread(at: point)
        vibrate(0.6)
        guard pressedThread == nil else { return motion.pressKnot(pressedThread) }
        (pressed, last) = (point, point)
        motion.press(at: place(point))
        onHold(true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pressedThread == nil, let point = touches.first?.location(in: self) else { return }
        let distance = SIMD2(Float((point.x - pressed.x) / radius), Float((pressed.y - point.y) / radius))
        let step = SIMD2(Float((point.x - last.x) / radius), Float((last.y - point.y) / radius))
        motion.drag(to: place(point), distance: distance, step: step)
        last = point
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pressedThread {
            motion.pressKnot(nil)
            onOpen(pressedThread)
            return
        }
        motion.letGo()
        onHold(false)
        if hypot(last.x - pressed.x, last.y - pressed.y) < 12 { onTap?() } else { vibrate(1) }
    }

    /// The finger went on to move the whole space.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        motion.pressKnot(nil)
        guard pressedThread == nil else { return }
        motion.letGo()
        onHold(false)
    }

    /// In radiuses from the centre, up being positive.
    private func place(_ point: CGPoint) -> SIMD2<Float> {
        SIMD2(Float((point.x - bounds.midX) / radius), Float((bounds.midY - point.y) / radius))
    }
}
