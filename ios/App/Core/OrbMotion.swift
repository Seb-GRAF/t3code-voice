import Foundation
import simd

/// What the orb shows, besides the voices.
enum OrbMood: Equatable {
    /// No call.
    case rest
    /// The app looks for the companion, or for the call it lost.
    case searching(lost: Bool)
    case microphoneClosed
    case microphoneOpen
    /// The last call failed.
    case failed

    var isLive: Bool { self == .microphoneClosed || self == .microphoneOpen }
}

/// A message that leaves the orb for something on screen, or news that comes back from it.
struct OrbFlight: Equatable {
    let id = UUID()
    /// From the centre of the orb, in radiuses, up being positive.
    let place: SIMD2<Float>
    let leaves: Bool
    let isUser: Bool
}

/// What the shaders draw: `OrbUniforms` in Orb.metal has the same fields in the same order.
struct OrbUniforms: Equatable {
    var size = SIMD2<Float>(1, 1)
    var touch = SIMD2<Float>(0, 0)
    /// How far the finger pulled the ball from its place.
    var pull = SIMD2<Float>(0, 0)
    /// How far the phone leans.
    var tilt = SIMD2<Float>(0, 0)
    var time: Float = 0
    /// How far the skeins turned, how far the light ran along the threads, and how far a finger
    /// rolled the whole ball.
    var spin: Float = 0
    var flow: Float = 0
    var roll: Float = 0
    /// Each of these goes from 0 to 1. The colours are how much of the ball is wound with them.
    var live: Float = 0
    var user: Float = 0
    var assistant: Float = 0
    var acting: Float = 0
    /// 1 when the threads fly around a bare core.
    var unwind: Float = 0
    var slack: Float = 0
    var press: Float = 0
    /// How much larger than its size the ball is.
    var swell: Float = 0
    /// The bright beat of an event, and the wave that leaves the centre with it.
    var flash: Float = 0
    var shockAge: Float = 10
    /// How old the newest of the voice samples is, in samples.
    var voiceAge: Float = 0
    var dark: Float = 1
    /// 0 with Reduce Motion: the light still follows the voices, the threads stay in place.
    var motion: Float = 1
    /// How many threads of T3 wait for the user, and how many run.
    var waiting: Float = 0
    var running: Float = 0
    private var unused: Float = 0
    /// The loud syllables that make threads whip: which ones, since when, how strong.
    var whips = (SIMD4<Float>(0, 10, 0, 0), SIMD4<Float>(0, 10, 0, 0), SIMD4<Float>(0, 10, 0, 0), SIMD4<Float>(0, 10, 0, 0))
    /// Place, age, and 1 when it leaves; the colour is the sign of the age.
    var flights = (SIMD4<Float>(0, 0, 10, 0), SIMD4<Float>(0, 0, 10, 0), SIMD4<Float>(0, 0, 10, 0), SIMD4<Float>(0, 0, 10, 0))
    /// The last half second of each voice, the newest first: it takes that long to cross the ball.
    var userVoice = SIMD32<Float>()
    var assistantVoice = SIMD32<Float>()

    static func == (left: OrbUniforms, right: OrbUniforms) -> Bool {
        withUnsafeBytes(of: left) { left in withUnsafeBytes(of: right) { left.elementsEqual($0) } }
    }
}

/// One band of threads around the ball: `Skein` in Orb.metal.
struct OrbSkein {
    /// What it turns around, and its radius.
    var axis: SIMD4<Float>
    /// Where its thread starts, and its width.
    var start: SIMD4<Float>

    static let count = 15
}

/// A value on a spring: it goes past its target and comes back.
struct Spring<Value: SIMD> where Value.Scalar == Float {
    var value = Value()
    var velocity = Value()

    mutating func advance(_ seconds: Float, to target: Value, stiffness: Float, damping: Float) {
        // Small steps, or a late frame would throw it away.
        let steps = max(1, (seconds / 0.004).rounded(.up))
        let step = seconds / steps
        for _ in 0..<Int(steps) {
            velocity += ((target - value) * stiffness - velocity * damping) * step
            value += velocity * step
        }
    }
}

/// Moves the orb from one state to the next. Each value goes to its target at its own speed, from
/// wherever it is, so a change in the middle of another one never jumps.
struct OrbMotion {
    var mood = OrbMood.rest {
        didSet { if mood != oldValue { changed(from: oldValue) } }
    }
    var acting = false {
        // The work is done: the ball pulls its threads back in, and beats once they are there.
        didSet { if oldValue, !acting { shape.velocity -= 1.5 } }
    }
    var levels = VoiceLevels()
    var reduceMotion = false
    var waiting = 0
    var running = 0
    /// Where the finger pulls the ball, or nil when it is free.
    var finger: SIMD2<Float>?
    var tilt = SIMD2<Float>(0, 0)

    private(set) var uniforms = OrbUniforms()
    private var pull = Spring<SIMD2<Float>>()
    /// How much larger the ball is, on both axes.
    private var shape = Spring<SIMD2<Float>>()
    /// Below 0, the ball only draws itself tight before it lets go.
    private var unwinding = Self.tight
    private static let tight: Float = -0.16
    private var rollSpeed: Float = 0
    private var level = SIMD2<Float>(0, 0)
    /// The slow part of each voice: a syllable is loud when it stands out of it.
    private var average = SIMD2<Float>(0, 0)
    private var sinceWhip: Float = 0
    private var whipCount: Float = 0
    /// How long a message takes from the screen to the ball.
    static let flightTime: Float = 0.5
    /// The assistant is silent between two words, and still has the floor.
    private var silence: Float = 10

    enum Pace: Float {
        /// Only the breath of the orb and the light on its threads.
        case calm = 40
        case awake = 60
        case lively = 120
    }

    var pace: Pace {
        let isWinding = [uniforms.user, uniforms.assistant].contains { $0 > 0 && $0 < 1 }
        let isPulled = finger != nil || length(pull.velocity) > 0.02
        let isStill = max(level.x, level.y) < 0.04 && uniforms.flash < 0.02 && uniforms.unwind < 0.02
            && uniforms.acting < 0.02 && newestFlightAge > 1.5
        if isWinding || isPulled || !isStill { return .lively }
        return mood.isLive ? .awake : .calm
    }

    // MARK: Events

    mutating func press(at point: SIMD2<Float>) {
        uniforms.touch = point
        finger = SIMD2(0, 0)
    }

    /// The finger moved by `distance` since it pressed the ball, and by `step` just now.
    mutating func drag(to point: SIMD2<Float>, distance: SIMD2<Float>, step: Float) {
        uniforms.touch = point
        finger = distance
        rollSpeed += step * 9
    }

    mutating func letGo() {
        finger = nil
    }

    mutating func fly(_ flight: OrbFlight) {
        if flight.leaves { hit(from: flight.place, strength: 1.1) }
        withUnsafeMutableBytes(of: &uniforms.flights) { bytes in
            let flights = bytes.bindMemory(to: SIMD4<Float>.self)
            let oldest = flights.indices.max { abs(flights[$0].z) < abs(flights[$1].z) }!
            flights[oldest] = SIMD4(
                flight.place.x, flight.place.y, flight.isUser ? 0.001 : -0.001, flight.leaves ? 1 : 0
            )
        }
    }

    /// The ball gives way to what leaves it or lands on it.
    private mutating func hit(from place: SIMD2<Float>, strength: Float) {
        shape.velocity -= 0.6 * strength
        pull.velocity -= normalize(place) * strength
    }

    private var newestFlightAge: Float {
        withUnsafeBytes(of: uniforms.flights) { $0.bindMemory(to: SIMD4<Float>.self).map { abs($0.z) }.min()! }
    }

    private mutating func changed(from old: OrbMood) {
        // The ball draws itself tight before it unwinds, and when the call is over.
        if case .searching = mood { shape.velocity -= 2.2 }
        if old.isLive, mood == .rest { shape.velocity -= 1.9 }
    }

    /// A flash, and a wave from the centre.
    private mutating func beat(_ strength: Float) {
        uniforms.flash = strength
        uniforms.shockAge = 0
        shape.velocity += 2.5 * strength
    }

    // MARK: Time

    mutating func advance(_ seconds: Float, size: SIMD2<Float>, dark: Bool) {
        let live: Float = mood.isLive ? 1 : 0
        let isSearching = if case .searching = mood { true } else { false }
        let isLost = mood == .searching(lost: true)
        let works = acting && mood.isLive
        silence = levels.assistant > 0.08 ? 0 : silence + seconds
        let hasFloor = mood.isLive && (silence < 0.7 || works)

        func go(_ value: inout Float, to target: Float, speed: Float) {
            value += (target - value) * (1 - exp(-speed * seconds))
        }
        /// Winds or unwinds at a steady pace: a colour never fades in.
        func wind(_ value: inout Float, _ on: Bool, in duration: Float) {
            value = simd_clamp(value + (on ? 1 : -1) * seconds / duration, 0, 1)
        }
        go(&uniforms.live, to: isSearching ? 0.5 : live, speed: 4)
        wind(&uniforms.user, mood == .microphoneOpen, in: 0.7)
        wind(&uniforms.assistant, hasFloor, in: hasFloor ? 0.7 : 0.9)
        let (wasUnwound, wasActing) = (uniforms.unwind > 0, uniforms.acting > 0)
        wind(&uniforms.acting, works, in: works ? 0.8 : 0.26)
        let unwinds = isSearching && !reduceMotion
        unwinding = simd_clamp(unwinding + (unwinds ? seconds / 0.6 : -seconds / 0.45), Self.tight, 1)
        uniforms.unwind = max(0, unwinding)
        // The last thread is back in its place.
        if mood.isLive, wasUnwound && uniforms.unwind == 0 || wasActing && uniforms.acting == 0 { beat(1) }
        go(&uniforms.slack, to: mood == .failed ? 1 : isLost ? 0.45 : 0, speed: 2.5)
        go(&uniforms.press, to: finger == nil ? 0 : 1, speed: finger == nil ? 10 : 22)
        go(&uniforms.motion, to: reduceMotion ? 0 : 1, speed: 6)
        go(&uniforms.waiting, to: Float(min(waiting, 5)), speed: 2)
        go(&uniforms.running, to: Float(min(running, 5)), speed: 2)
        go(&uniforms.flash, to: 0, speed: 3.6)
        go(&uniforms.tilt.x, to: tilt.x * uniforms.motion, speed: 7)
        go(&uniforms.tilt.y, to: tilt.y * uniforms.motion, speed: 7)

        hear(seconds)
        spring(seconds)

        let busy = uniforms.acting + 1.6 * uniforms.unwind
        let turning = 0.10 + 0.06 * uniforms.live + 1.25 * busy + 0.22 * uniforms.assistant + 0.16 * uniforms.user
        uniforms.spin += seconds * turning * (1 - 0.85 * uniforms.slack) * uniforms.motion
        uniforms.flow += seconds * (0.6 + 1.8 * busy + 2.2 * uniforms.assistant + 2.2 * uniforms.user)
        uniforms.time += seconds
        uniforms.shockAge += seconds
        uniforms.size = size
        uniforms.dark = dark ? 1 : 0
        withUnsafeMutableBytes(of: &uniforms.whips) { bytes in
            let whips = bytes.bindMemory(to: SIMD4<Float>.self)
            for index in whips.indices { whips[index].y += seconds }
        }
        let arrival = withUnsafeMutableBytes(of: &uniforms.flights) { bytes in
            let flights = bytes.bindMemory(to: SIMD4<Float>.self)
            var arrival: SIMD2<Float>?
            for index in flights.indices {
                let age = abs(flights[index].z)
                flights[index].z += flights[index].z < 0 ? -seconds : seconds
                if flights[index].w == 0, age < Self.flightTime, age + seconds >= Self.flightTime {
                    arrival = SIMD2(flights[index].x, flights[index].y)
                }
            }
            return arrival
        }
        if let arrival {
            hit(from: arrival, strength: 1.8)
            beat(0.35)
        }
    }

    /// Follows the voices, keeps their last half second, and finds the loud syllables.
    private mutating func hear(_ seconds: Float) {
        let heard = SIMD2(mood == .microphoneOpen ? levels.user : 0, levels.assistant)
        for voice in 0...1 {
            let speed: Float = heard[voice] > level[voice] ? 34 : 11
            level[voice] += (heard[voice] - level[voice]) * (1 - exp(-speed * seconds))
            average[voice] += (heard[voice] - average[voice]) * (1 - exp(-3 * seconds))
        }
        uniforms.voiceAge += seconds * 60
        while uniforms.voiceAge >= 1 {
            uniforms.voiceAge -= 1
            for index in stride(from: 31, to: 0, by: -1) {
                uniforms.userVoice[index] = uniforms.userVoice[index - 1]
                uniforms.assistantVoice[index] = uniforms.assistantVoice[index - 1]
            }
            (uniforms.userVoice[0], uniforms.assistantVoice[0]) = (level.x, level.y)
        }
        sinceWhip += seconds
        let voice = level.y > level.x ? 1 : 0
        let strength = level[voice] - average[voice]
        guard sinceWhip > 0.16, level[voice] > 0.45, strength > 0.14, !reduceMotion else { return }
        sinceWhip = 0
        whipCount += 1
        withUnsafeMutableBytes(of: &uniforms.whips) { bytes in
            let whips = bytes.bindMemory(to: SIMD4<Float>.self)
            whips[Int(whipCount) % whips.count] = SIMD4(whipCount, 0, min(1, strength * 2.2), Float(voice))
        }
    }

    private mutating func spring(_ seconds: Float) {
        let loudness = max(level.x * 0.045, level.y * 0.085) * uniforms.motion
        let size = (mood.isLive ? 0 : -0.02) + loudness - 0.05 * uniforms.press
        shape.advance(seconds, to: SIMD2(size, size), stiffness: 150, damping: 13)
        uniforms.swell = shape.value.x

        let reach = finger.map { $0 * 0.5 / (1 + length($0)) } ?? SIMD2(0, 0)
        pull.advance(seconds, to: reach, stiffness: finger == nil ? 210 : 420, damping: finger == nil ? 9 : 30)
        uniforms.pull = pull.value * uniforms.motion

        rollSpeed *= exp(-1.8 * seconds)
        uniforms.roll += rollSpeed * seconds * uniforms.motion
    }

    /// The bands of the ball, the outer one first. The same for each pixel, so the GPU gets them.
    var skeins: [OrbSkein] {
        (0..<OrbSkein.count).map { index in
            let n = Float(index)
            func hash(_ value: Float) -> Float {
                let product = sin(value * 127.1 + 3.7) * 43758.5453
                return product - floor(product)
            }
            let h1 = hash(n + 1), h2 = hash(n + 7), h3 = hash(n + 13)
            let y = 1 - 2 * (n + 0.5) / Float(OrbSkein.count), ring = sqrt(1 - y * y), around = n * 2.39996 * 3
            let turn = simd_quatf(
                angle: uniforms.spin * (0.35 + 0.45 * h2) * (index % 2 == 0 ? -1 : 1),
                axis: normalize(SIMD3(0.3, 1, 0.2))
            )
            let sway = simd_quatf(angle: 0.5 * sin(uniforms.spin * 0.31 + n * 1.9), axis: SIMD3(1, 0, 0))
            let axis = normalize(sway.act(turn.act(SIMD3(cos(around) * ring, y, sin(around) * ring))))
            let side = normalize(cross(axis, abs(axis.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
            let radius = 1 - 0.002 * n + uniforms.slack * 0.10 * (h3 - 0.3) - 0.22 * uniforms.unwind
            return OrbSkein(axis: SIMD4(axis, radius), start: SIMD4(side, 0.13 + 0.13 * h1))
        }
    }
}
