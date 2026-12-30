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

/// A message that leaves the orb for a thread, or news that comes back from it.
struct OrbFlight: Equatable {
    let id = UUID()
    /// Nil for a message to the assistant.
    let thread: String?
    /// Where the thread is when it has no knot around the ball: from the centre of the orb, in
    /// radiuses, up being positive.
    let place: SIMD2<Float>
    let leaves: Bool
    let isUser: Bool
}

/// A thread of T3 around the ball.
struct OrbThread: Equatable {
    let id: String
    /// Its agent stopped until the user answers. Otherwise it runs.
    let waits: Bool
}

/// What the shaders draw: `OrbUniforms` in Orb.metal has the same fields in the same order.
struct OrbUniforms: Equatable {
    /// From the screen to the ball, as the finger and the lean of the phone turned it.
    var turned = matrix_identity_float3x3
    var size = SIMD2<Float>(1, 1)
    var touch = SIMD2<Float>(0, 0)
    /// How far the finger pulled the ball from its place.
    var pull = SIMD2<Float>(0, 0)
    /// Where the threads that wait for the user pull the ball.
    var tug = SIMD2<Float>(0, 0)
    /// How far the phone leans.
    var tilt = SIMD2<Float>(0, 0)
    var time: Float = 0
    /// How far the skeins turned, and how far the light ran along the threads.
    var spin: Float = 0
    var flow: Float = 0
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
    private var unused = SIMD2<Float>(0, 0)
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

/// One drop of the glass: `Drop` in Glass.metal.
struct OrbDrop {
    var place: SIMD2<Float>
    var size: Float
    /// How near two drops start to melt into each other.
    var melt: Float
    /// Its colour, from 0 for a thread that runs to 1 for one that waits. Below 0 it has the
    /// colour of the ball.
    var waits: Float
    private let unused: Float = 0

    init(place: SIMD2<Float>, size: Float, melt: Float, waits: Float = -1) {
        (self.place, self.size, self.melt, self.waits) = (place, size, melt, waits)
    }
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
    /// How many times the user cut the assistant.
    var cuts = 0 {
        didSet { if cuts != oldValue { cut() } }
    }
    var levels = VoiceLevels()
    var reduceMotion = false
    var isCalm = false
    /// The threads around the ball, `places.count` at most.
    var threads: [OrbThread] = [] {
        didSet { if threads != oldValue { arrange() } }
    }
    /// The ball holds all its threads, to leave the middle of the screen.
    var holdsThreads = false
    private(set) var knots: [Knot] = []
    /// Where the finger pulls the ball, or nil when it is free.
    var finger: SIMD2<Float>?
    /// Where the user writes, from the centre of the ball in radiuses, or nil.
    var field: SIMD2<Float>?
    var tilt = SIMD2<Float>(0, 0)

    private(set) var uniforms = OrbUniforms()
    /// Its body, when it is a character.
    var character = CharacterMotion()
    private var pull = Spring<SIMD2<Float>>()
    /// How much larger the ball is, on both axes.
    private var shape = Spring<SIMD2<Float>>()
    /// Below 0, the ball only draws itself tight before it lets go.
    private var unwinding = Self.tight
    private static let tight: Float = -0.16
    private var press = Spring<SIMD2<Float>>()
    /// How the ball lies, how fast it turns around the axes of the screen, and how far the finger
    /// went since the last frame.
    private var lies = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    private(set) var turning = SIMD2<Float>(0, 0)
    private var dragged = SIMD2<Float>(0, 0)
    /// How far a finger turned the ball since the start, in radians.
    private(set) var turns: Float = 0
    private var level = SIMD2<Float>(0, 0)
    /// The slow part of each voice: a syllable is loud when it stands out of it.
    private var average = SIMD2<Float>(0, 0)
    private var sinceWhip: Float = 10
    private var whipCount: Float = 0
    /// How long a message takes from the screen to the ball.
    static let flightTime: Float = 0.5
    /// The assistant is silent between two words, and still has the floor.
    private var silence: Float = 10
    /// The user took the floor from the assistant.
    private var isCut = false

    enum Pace: Float {
        /// Only the breath of the orb and the light on its threads.
        case calm = 30
        case awake = 60
        case lively = 120
    }

    var pace: Pace {
        let isWinding = [uniforms.user, uniforms.assistant].contains { $0 > 0 && $0 < 1 }
        let isPulled = finger != nil || length(pull.velocity) > 0.02 || length(turning) > 0.05
            // Their sway alone never goes faster than 0.05.
            || knots.contains { length($0.orbit.velocity) > 0.08 }
        let isStill = max(level.x, level.y) < 0.04 && uniforms.flash < 0.02 && uniforms.unwind < 0.02
            && uniforms.acting < 0.02 && newestFlightAge > 1.5
        if isWinding || isPulled || !isStill { return .lively }
        return mood.isLive ? .awake : .calm
    }

    /// Some threads are away from the ball. The GPU has nothing to do for them otherwise.
    var hasFreeThreads: Bool {
        uniforms.unwind > 0 || uniforms.acting > 0 || uniforms.slack > 0.01 || sinceWhip < 0.7 || newestFlightAge < 1.5
            || max(uniforms.userVoice.max(), uniforms.assistantVoice.max()) > 0.15
    }

    // MARK: Events

    mutating func press(at point: SIMD2<Float>) {
        uniforms.touch = point
        finger = SIMD2(0, 0)
    }

    /// The finger moved by `distance` since it pressed the ball, and by `step` just now.
    mutating func drag(to point: SIMD2<Float>, distance: SIMD2<Float>, step: SIMD2<Float>) {
        uniforms.touch = point
        finger = distance
        dragged += step
    }

    mutating func letGo() {
        finger = nil
    }

    mutating func fly(_ flight: OrbFlight) {
        let knot = holdsThreads ? nil : knots.first { $0.id == flight.thread }
        // A knot brings its news itself.
        guard flight.leaves || knot == nil else { return }
        let place = knot?.place ?? flight.place
        if flight.leaves { hit(from: place, strength: 1.1) }
        withUnsafeMutableBytes(of: &uniforms.flights) { bytes in
            let flights = bytes.bindMemory(to: SIMD4<Float>.self)
            let oldest = flights.indices.max { abs(flights[$0].z) < abs(flights[$1].z) }!
            flights[oldest] = SIMD4(place.x, place.y, flight.isUser ? 0.001 : -0.001, flight.leaves ? 1 : 0)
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

    /// The thread of the voice breaks: its colour goes at once, and the ball draws itself tight.
    private mutating func cut() {
        (levels.assistant, level.y, silence, isCut) = (0, 0, 10, true)
        shape.velocity -= 3
        character.startle()
    }

    /// A flash, and a wave from the centre.
    private mutating func beat(_ strength: Float) {
        uniforms.flash = strength
        uniforms.shockAge = 0
        shape.velocity += 2.5 * strength
    }

    // MARK: The threads of T3

    /// The knot of a thread, on its orbit around the ball.
    struct Knot {
        let id: String
        fileprivate(set) var waits: Bool
        /// Which of the places it has.
        fileprivate var slot: Int
        /// Its thread is over: the ball winds it in.
        fileprivate var isOver = false
        /// The angle, and how far it is from the ball: 0 in it, 1 on the orbit.
        fileprivate var orbit: Spring<SIMD2<Float>>
        /// From 0 while it runs to 1 while it waits.
        fileprivate(set) var warmth: Float
        fileprivate(set) var place = SIMD2<Float>(0, 0)
        fileprivate(set) var size: Float = 0
        /// Follows the knot from behind: its thread hangs back when it moves, or when the ball turns.
        fileprivate var trail = Spring<SIMD2<Float>>()
        fileprivate(set) var isPressed = false

        var angle: Float { orbit.value.x }
        var reach: Float { orbit.value.y }
        var sway: SIMD2<Float> { trail.value - place }
    }

    /// The angles of the orbit, without the bottom, where the words are. The threads that wait take
    /// the first free one, near the thumb, and those that run the last one.
    static let places: [Float] = [-0.66, 3.80, 3.20, -0.02, 2.58, 0.62]
    /// Where the number of the threads that have no place goes.
    static let restPlace = SIMD2<Float>(0, 1.42)

    private mutating func arrange() {
        for index in knots.indices where !threads.contains(where: { $0.id == knots[index].id }) {
            knots[index].isOver = true
        }
        for (order, thread) in threads.enumerated() {
            let index = knots.firstIndex { $0.id == thread.id }
            if let index, knots[index].waits == thread.waits, !knots[index].isOver { continue }
            let taken = knots.indices.filter { $0 != index && !knots[$0].isOver }.map { knots[$0].slot }
            let free = Self.places.indices.filter { !taken.contains($0) }
            guard let slot = thread.waits ? free.first : free.last else { continue }
            if let index {
                (knots[index].waits, knots[index].slot, knots[index].isOver) = (thread.waits, slot, false)
                if thread.waits { beat(0.3) }
            } else {
                // They leave the ball one after the other, already on their way to their place.
                let start = SIMD2(Self.places[slot] - 0.5, -0.25 * Float(order))
                knots.append(Knot(
                    id: thread.id, waits: thread.waits, slot: slot, orbit: Spring(value: start), warmth: thread.waits ? 1 : 0
                ))
                hit(from: Self.onOrbit(start.x), strength: 0.7)
            }
        }
    }

    private static func onOrbit(_ angle: Float) -> SIMD2<Float> {
        SIMD2(cos(angle) * 1.30, sin(angle) * 1.40)
    }

    /// While the ball is unwound, there is nothing to tie them to.
    private var windsThreads = false
    private var windsSince: Float = -10

    private mutating func moveKnots(_ seconds: Float) {
        var pulls = SIMD2<Float>(0, 0)
        if windsThreads != (holdsThreads || uniforms.unwind > 0) {
            windsThreads.toggle()
            windsSince = uniforms.time
        }
        // The ball pushes them away when a voice makes it larger.
        let push = 0.3 * (max(0, uniforms.swell) + max(uniforms.userVoice[4] * 0.06, uniforms.assistantVoice[4] * 0.10))
        for index in knots.indices {
            // They go in and come out one after the other.
            let isWound = uniforms.time - windsSince > 0.05 * Float(index) ? windsThreads : !windsThreads
            let slot = Float(knots[index].slot)
            // They all sway together, and each a little on its own.
            let sway = 0.085 * sin(uniforms.time * 0.31) + 0.045 * sin(uniforms.time * 0.53 + slot * 2.1)
            let target = SIMD2(
                Self.places[knots[index].slot] + sway * uniforms.motion,
                knots[index].isOver || isWound ? 0 : 1
            )
            knots[index].orbit.advance(seconds, to: target, stiffness: 46, damping: 9.5)
            knots[index].warmth += ((knots[index].waits ? 1 : 0) - knots[index].warmth) * (1 - exp(-5 * seconds))
            let reach = max(0, knots[index].reach), away = Self.onOrbit(knots[index].angle)
            let float = 0.022 * sin(uniforms.time * 0.9 + slot * 1.7) * uniforms.motion
            let grown = 0.72 + (0.28 + float + push * uniforms.motion) * reach
            knots[index].place = away * grown + uniforms.pull * 0.55
            knots[index].trail.velocity += turning * 1.2 * seconds
            knots[index].trail.advance(seconds, to: knots[index].place, stiffness: 34, damping: 4)
            let near = 1 - 0.13 * away.y
            let wanted = 0.118 * near * min(1, reach) * (knots[index].isPressed ? 1.3 : 1)
            knots[index].size += (wanted - knots[index].size) * (1 - exp(-16 * seconds))
            pulls += away * knots[index].warmth * min(1, reach)
        }
        let strength = 0.13 + 0.05 * sin(uniforms.time * 2.6)
        uniforms.tug = pulls / max(length(pulls), 1) * strength
        if let index = knots.firstIndex(where: { $0.isOver && $0.reach < 0.04 }) {
            let knot = knots.remove(at: index)
            guard !holdsThreads else { return }
            hit(from: knot.place, strength: 1.4)
            beat(0.4)
        }
    }

    /// The ball of glass, the threads of T3 around it, what flies between them, and the drops the
    /// ball falls into while it looks for the Mac.
    var drops: [OrbDrop] {
        let unwind = uniforms.unwind, time = uniforms.time
        var drops = [OrbDrop(place: uniforms.pull, size: 1 - 0.50 * unwind, melt: 0)]
        drops += knots.map { knot in
            OrbDrop(
                place: knot.place, size: knot.size * 1.12,
                melt: (0.10 + 0.24 * max(0, 1 - knot.reach)) * min(1, knot.size * 9), waits: knot.warmth
            )
        }
        if unwind > 0 {
            // Each at its own pace, so that they catch up with each other and melt together.
            drops += (0..<5).map { index in
                let n = Float(index), angle = time * (1.5 + 0.22 * n) + n * 2.4
                let away = 0.3 + (0.42 + 0.24 * sin(time * 2.1 + n * 1.9)) * unwind
                return OrbDrop(place: SIMD2(cos(angle), sin(angle)) * away, size: (0.30 - 0.045 * n) * unwind, melt: 0.34)
            }
        }
        withUnsafeBytes(of: uniforms.flights) { bytes in
            for flight in bytes.bindMemory(to: SIMD4<Float>.self) where abs(flight.z) < Self.flightTime {
                let done = abs(flight.z) / Self.flightTime, way = flight.w == 1 ? done : 1 - done
                let place = SIMD2(flight.x, flight.y), start = normalize(place) * 0.7
                drops.append(OrbDrop(
                    place: start + (place - start) * way * way, size: 0.10 * sqrt(sin(done * .pi)), melt: 0.24, waits: flight.z > 0 ? 1 : 0
                ))
            }
        }
        return drops
    }

    /// The knot under a finger.
    func knot(at point: SIMD2<Float>, within distance: Float) -> Knot? {
        knots.filter { !$0.isOver && !windsThreads && simd_distance($0.place, point) < distance }
            .min { simd_distance($0.place, point) < simd_distance($1.place, point) }
    }

    mutating func pressKnot(_ id: String?) {
        for index in knots.indices { knots[index].isPressed = knots[index].id == id }
    }

    // MARK: Time

    mutating func advance(_ seconds: Float, size: SIMD2<Float>, dark: Bool) {
        let live: Float = mood.isLive ? 1 : 0
        let isSearching = if case .searching = mood { true } else { false }
        let isLost = mood == .searching(lost: true)
        let works = acting && mood.isLive
        silence = levels.assistant > 0.08 ? 0 : silence + seconds
        let hasFloor = mood.isLive && (silence < 0.7 || works)
        if hasFloor { isCut = false }

        func go(_ value: inout Float, to target: Float, speed: Float) {
            value += (target - value) * (1 - exp(-speed * seconds))
        }
        /// Winds or unwinds at a steady pace: a colour never fades in.
        func wind(_ value: inout Float, _ on: Bool, in duration: Float) {
            value = simd_clamp(value + (on ? 1 : -1) * seconds / duration, 0, 1)
        }
        go(&uniforms.live, to: isSearching ? 0.5 : live, speed: 4)
        wind(&uniforms.user, mood == .microphoneOpen, in: 0.7)
        wind(&uniforms.assistant, hasFloor, in: hasFloor ? 0.7 : isCut ? 0.28 : 0.9)
        let (wasUnwound, wasActing) = (uniforms.unwind > 0, uniforms.acting > 0)
        wind(&uniforms.acting, works, in: works ? 0.8 : 0.26)
        let unwinds = isSearching && !reduceMotion
        unwinding = simd_clamp(unwinding + (unwinds ? seconds / 0.6 : -seconds / 0.45), Self.tight, 1)
        uniforms.unwind = max(0, unwinding)
        // The last thread is back in its place.
        if mood.isLive, wasUnwound && uniforms.unwind == 0 || wasActing && uniforms.acting == 0 { beat(1) }
        go(&uniforms.slack, to: mood == .failed ? 1 : isLost ? 0.45 : 0, speed: 2.5)
        go(&uniforms.motion, to: reduceMotion ? 0 : isCalm ? 0.45 : 1, speed: 6)
        go(&uniforms.flash, to: 0, speed: 3.6)
        go(&uniforms.tilt.x, to: tilt.x * uniforms.motion, speed: 7)
        go(&uniforms.tilt.y, to: tilt.y * uniforms.motion, speed: 7)

        hear(seconds)
        spring(seconds)
        moveKnots(seconds)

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
        var character = character
        character.advance(seconds, with: self)
        self.character = character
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
        let size = (mood.isLive ? 0 : -0.02) + loudness - 0.05 * uniforms.press - 0.05 * uniforms.acting
        shape.advance(seconds, to: SIMD2(size, size), stiffness: 150, damping: 13)
        uniforms.swell = shape.value.x

        press.advance(seconds, to: finger == nil ? SIMD2(0, 0) : SIMD2(1, 1), stiffness: 380, damping: 20)
        uniforms.press = press.value.x
        let reach = finger.map { $0 * 0.34 / (1 + length($0)) } ?? SIMD2(0, 0)
        pull.advance(seconds, to: reach, stiffness: finger == nil ? 210 : 420, damping: finger == nil ? 9 : 30)
        uniforms.pull = pull.value * uniforms.motion

        // The finger holds the silk. Then the ball goes on by itself, and slows down.
        if finger == nil {
            turning *= exp(-1.5 * seconds)
        } else if seconds > 0 {
            turning += (dragged / seconds - turning) * (1 - exp(-28 * seconds))
        }
        dragged = SIMD2(0, 0)
        let turn = turning * seconds * uniforms.motion, angle = length(turn)
        turns += angle
        if angle > 1e-5 { lies = (simd_quatf(angle: angle, axis: SIMD3(-turn.y, turn.x, 0) / angle) * lies).normalized }
        let leaning = simd_quatf(angle: uniforms.tilt.x, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: uniforms.tilt.y, axis: SIMD3(1, 0, 0))
        uniforms.turned = simd_float3x3((leaning * lies).inverse)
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
            // The belt stays across the ball.
            let axis = index == 0
                ? normalize(SIMD3(0.42 + 0.10 * sin(uniforms.time * 0.23), 1, 0.34 + 0.08 * sin(uniforms.time * 0.31)))
                : normalize(sway.act(turn.act(SIMD3(cos(around) * ring, y, sin(around) * ring))))
            let side = normalize(cross(axis, abs(axis.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
            let radius = 1 - 0.002 * n + uniforms.slack * 0.10 * (h3 - 0.3) - 0.22 * uniforms.unwind
            // It is tight while the microphone is closed.
            let width = index == 0 ? 0.095 + 0.055 * uniforms.user : 0.13 + 0.13 * h1
            return OrbSkein(axis: SIMD4(axis, radius), start: SIMD4(side, width))
        }
    }
}
