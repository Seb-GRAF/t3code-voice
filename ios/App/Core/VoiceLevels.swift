import Foundation

/// How loud each side of the call is now, from 0 (silence) to 1 (a loud voice).
struct VoiceLevels: Equatable {
    var user: Float = 0
    var assistant: Float = 0
}

/// Turns WebRTC's running total of sound energy into a level. The energy and the seconds only
/// grow, so what counts is what was added since the last reading.
struct VoiceMeter {
    private var energy: Double?
    private var seconds = 0.0
    private(set) var level: Float = 0

    mutating func read(energy: Double, seconds: Double) {
        defer { (self.energy, self.seconds) = (energy, seconds) }
        // The total starts again from zero with a new connection.
        guard let last = self.energy, seconds > self.seconds, energy >= last else { return }
        let loudness = 10 * log10(max((energy - last) / (seconds - self.seconds), 1e-9))
        // A calm voice is around -30 dB, and the noise of a room under -50 dB.
        level = Float(min(1, max(0, (loudness + 48) / 34)))
    }
}
