import CoreMotion

/// How the phone leans away from the way it was just held, so that the light of the orb turns
/// with the hand. Only one thread uses it.
final class PhoneLean {
    private let manager = CMMotionManager()
    /// The way the hand holds the phone. It follows slowly.
    private var usual: SIMD2<Float>?

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1 / 30
        manager.startDeviceMotionUpdates()
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        usual = nil
    }

    func now() -> SIMD2<Float> {
        guard let gravity = manager.deviceMotion?.gravity else { return SIMD2(0, 0) }
        let held = SIMD2(Float(gravity.x), Float(gravity.z))
        let usual = self.usual ?? held
        self.usual = usual + (held - usual) * 0.01
        return ((held - usual) * 0.9).clamped(lowerBound: SIMD2(repeating: -0.35), upperBound: SIMD2(repeating: 0.35))
    }
}
