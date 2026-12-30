import MetalKit
import SwiftUI

/// The orb: what the app wants of it, and the finger on it. `OrbDrawing` moves and draws it, so
/// SwiftUI has nothing to do meanwhile.
struct OrbView: UIViewRepresentable {
    /// How far threads and light go around the ball, in radiuses: `margin` in Orb.h.
    static let margin: CGFloat = 2.4

    var mood: OrbMood
    var matter = OrbMatter.silk
    var character = CharacterStyle()
    var acting = false
    var cuts = 0
    /// The threads that turn around it, and how many more have no place there.
    var threads: [OrbThread] = []
    var others = 0
    /// It holds its threads wound, to leave the middle of the screen.
    var holdsThreads = false
    /// Where the user writes, from the centre of the orb in radiuses, or nil.
    var field: SIMD2<Float>?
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
        view.drawing.with { motion in
            motion.mood = mood
            motion.acting = acting
            motion.cuts = cuts
            motion.threads = threads
            motion.holdsThreads = holdsThreads
            motion.field = field
            motion.reduceMotion = reduceMotion
            motion.isCalm = isCalm
            motion.character.style = character
        }
        view.drawing.show(matter, isDark: colorScheme == .dark)
        view.flight = flight
        view.levels = mood.isLive ? levels : nil
        view.onTap = onTap
        view.onHold = onHold
        view.onOpen = onOpen
        view.vibrates = vibrates
        view.rest.text = "+\(others)"
        view.rest.isHidden = others == 0 || holdsThreads
        view.isPaused = scenePhase == .background || isHidden
    }

    static func dismantleUIView(_ view: OrbLayerView, coordinator: ()) {
        view.levels = nil
        view.drawing.stop()
    }
}

final class OrbLayerView: UIView {
    private(set) lazy var drawing = OrbDrawing(
        layer: layer as! CAMetalLayer,
        // The threads pass under the finger, then more and more softly as the ball slows down.
        onTick: { [weak self] in self?.vibrate(min(0.7, 0.16 + 0.07 * (self?.speed ?? 0))) },
        onReady: { [weak self] in UIView.animate(withDuration: 0.4) { self?.alpha = 1 } }
    )
    var onTap: (@MainActor () -> Void)?
    var onHold: @MainActor (Bool) -> Void = { _ in }
    var onOpen: @MainActor (String) -> Void = { _ in }
    var vibrates = true
    /// How loud the call is, or nil without a call.
    var levels: (@MainActor () -> VoiceLevels)? {
        didSet { if (levels == nil) != (oldValue == nil) { listenOrNot() } }
    }
    var flight: OrbFlight? {
        didSet { if let flight, flight != oldValue { drawing.with { $0.fly(flight) } } }
    }
    /// The number of the threads that have no place around the ball.
    let rest = UILabel()

    override static var layerClass: AnyClass { CAMetalLayer.self }
    private var listening: Timer?
    private let haptics = UIImpactFeedbackGenerator(style: .soft)
    /// Where the finger pressed, on which thread, and where it was last.
    private var pressed = CGPoint.zero
    private var pressedThread: String?
    private var last = CGPoint.zero

    var isPaused = true {
        didSet { if isPaused != oldValue { drawing.run(!isPaused) } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        alpha = 0
        let layer = layer as! CAMetalLayer
        layer.device = OrbRenderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = false
        layer.framebufferOnly = true
        rest.font = .preferredFont(forTextStyle: .headline)
        rest.textColor = UIColor(Color.inkSoft)
        rest.textAlignment = .center
        addSubview(rest)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Three sizes, so that a moving orb does not ask for new buffers at each frame. A large orb
    /// has two pixels per point: its threads are thick enough, and it costs half the work.
    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width * (bounds.width > 200 ? 2 : traitCollection.displayScale)
        let step = [360, 720].first { side <= $0 } ?? side.rounded(), layer = layer as! CAMetalLayer
        if layer.drawableSize.width != step { layer.drawableSize = CGSize(width: step, height: step) }
        let place = OrbMotion.restPlace
        rest.sizeToFit()
        rest.center = CGPoint(x: bounds.midX + CGFloat(place.x) * radius, y: bounds.midY - CGFloat(place.y) * radius)
    }

    /// WebRTC knows how loud a voice is every 50 ms at most.
    private func listenOrNot() {
        listening?.invalidate()
        listening = levels.map { _ in
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let levels = self.levels?() else { return }
                    self.drawing.with { $0.levels = levels }
                }
            }
            // Also while a finger scrolls the words.
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
        drawing.with { $0.levels = VoiceLevels() }
    }

    private var speed: CGFloat { drawing.with { CGFloat(simd_length($0.turning)) } }

    // MARK: Touch

    private var radius: CGFloat { bounds.width / 2 / OrbView.margin }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard onTap != nil else { return false }
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= max(radius, 24) * 1.08 || thread(at: point) != nil
    }

    private func thread(at point: CGPoint) -> String? {
        drawing.with { $0.knot(at: place(point), within: Float(24 / radius))?.id }
    }

    private func vibrate(_ intensity: CGFloat) {
        if vibrates { haptics.impactOccurred(intensity: intensity) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self) else { return }
        pressedThread = thread(at: point)
        vibrate(0.6)
        // Ready for the ticks of a ball that is turned.
        haptics.prepare()
        guard pressedThread == nil else { return drawing.with { $0.pressKnot(pressedThread) } }
        (pressed, last) = (point, point)
        drawing.with { $0.press(at: place(point)) }
        onHold(true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pressedThread == nil, let point = touches.first?.location(in: self) else { return }
        let distance = SIMD2(Float((point.x - pressed.x) / radius), Float((pressed.y - point.y) / radius))
        let step = SIMD2(Float((point.x - last.x) / radius), Float((last.y - point.y) / radius))
        drawing.with { $0.drag(to: place(point), distance: distance, step: step) }
        last = point
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pressedThread {
            drawing.with { $0.pressKnot(nil) }
            onOpen(pressedThread)
            return
        }
        drawing.with { $0.letGo() }
        onHold(false)
        if hypot(last.x - pressed.x, last.y - pressed.y) < 12 { onTap?() } else { vibrate(1) }
    }

    /// The finger went on to move the whole space.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        drawing.with { $0.pressKnot(nil) }
        guard pressedThread == nil else { return }
        drawing.with { $0.letGo() }
        onHold(false)
    }

    /// In radiuses from the centre, up being positive.
    private func place(_ point: CGPoint) -> SIMD2<Float> {
        SIMD2(Float((point.x - bounds.midX) / radius), Float((bounds.midY - point.y) / radius))
    }
}
