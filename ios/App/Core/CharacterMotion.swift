import Foundation
import simd

/// One eye: `CharacterEye` in Character.metal.
struct CharacterEye {
    /// Where it is, as a direction from the middle of the body, and its size.
    var place = SIMD4<Float>()
    /// How far the upper and the lower lid are closed, how much they slope, and how wide the eye is.
    var lids = SIMD4<Float>()
}

/// What the shaders draw: `Character` in Character.metal has the same fields in the same order.
struct CharacterUniforms {
    /// From the body as it was made to the screen.
    var turned = matrix_identity_float3x3
    var eyes = (CharacterEye(), CharacterEye())
    /// Of each lobe: how far it leans out from upright, how far its middle is from the one of the
    /// ball, and how wide it is.
    var lobes = (SIMD3<Float>(), SIMD3<Float>())
    var base = SIMD4<Float>(), shade = SIMD4<Float>(), tip = SIMD4<Float>()
    var lean = SIMD2<Float>()
    var squash: Float = 0
    var hop: Float = 0
    var sad: Float = 0
    var voice: Float = 0
}

/// The wool of the character, as light.
struct CharacterWool {
    let base, shade: SIMD3<Float>

    init(_ base: UInt32, shade: UInt32) {
        func light(_ hex: UInt32) -> SIMD3<Float> {
            let parts = SIMD3(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255)) / 255
            return SIMD3(pow(parts.x, 2.2), pow(parts.y, 2.2), pow(parts.z, 2.2))
        }
        (self.base, self.shade) = (light(base), light(shade))
    }

    init(base: SIMD3<Float>, shade: SIMD3<Float>) {
        (self.base, self.shade) = (base, shade)
    }
}

extension CharacterColour {
    var wool: CharacterWool {
        switch self {
        case .violet: CharacterWool(0xCDB8FF, shade: 0x6440B8)
        case .pink: CharacterWool(0xFFB3D2, shade: 0xB23C7C)
        case .ecru: CharacterWool(0xFFF0DA, shade: 0xB89878)
        case .grey: CharacterWool(0xD0D4DE, shade: 0x585D6C)
        }
    }
}

extension CharacterEyes {
    var size: Float {
        switch self {
        case .round: 1
        case .small: 0.76
        case .large: 1.26
        }
    }
}

/// Gives the orb a body that feels: where it looks, how far its lobes come out, when it blinks. All
/// it knows comes from `OrbMotion`, and each part goes to its place on its own spring.
struct CharacterMotion {
    enum Feeling { case resting, searching, lost, attentive, listening, thinking, speaking, waiting, content, failed }

    /// How the body holds itself.
    private struct Pose {
        /// How far the lids are closed, how far the lower ones push up, and how sad their slope is.
        var lids: Float = 0.12, low: Float = 0, sorrow: Float = 0
        var eyes: Float = 1
        /// Flatter above 0, taller below.
        var squash: Float = 0
        /// To the side, and towards the user.
        var tip: Float = 0, forward: Float = 0
        /// How far each lobe comes out of the ball.
        var lobes = SIMD2<Float>(0, 0)
        var look = SIMD2<Float>(0, 0)
    }

    var style = CharacterStyle()
    /// Its wool now: a new colour soaks in.
    private var wool: CharacterWool?
    private(set) var uniforms = CharacterUniforms()
    private(set) var feeling = Feeling.resting
    /// Since when it feels so.
    private var since: Float = 0
    private var silence: Float = 10
    private var contentFor: Float = 0
    /// The threads it knows, the last one that came, and for how long it still looks at it.
    private var known: [String] = []
    private var newest: String?
    private var looksFor: Float = 0
    private var writesFor: Float = 0

    private var glance = SIMD2<Float>(0, 0)
    private var glanceIn: Float = 1
    /// The thread it follows with its eyes, when it is curious.
    private var watched: String?
    private var blinkIn: Float = 1.4
    private var blinkAge: Float = 10
    private var chances: Float = 0

    private var eyes = Spring<SIMD2<Float>>()
    private var head = Spring<SIMD3<Float>>()
    /// How far the finger spun it, around itself and over.
    private var spin = Spring<SIMD2<Float>>()
    private var lean = Spring<SIMD2<Float>>()
    /// Its squash and its hop.
    private var body = Spring<SIMD2<Float>>()
    /// The upper lids, the lower ones, their slope, and the size of the eyes.
    private var lids = Spring<SIMD4<Float>>(value: SIMD4(0.3, 0, 0.2, 1))
    private var lobes = Spring<SIMD2<Float>>()
    private var sad: Float = 0

    /// Neither its eyes nor its head move.
    var isStill: Bool {
        blinkAge > 0.3 && length(eyes.velocity) < 0.03 && length(head.velocity) < 0.03 && length(spin.velocity) < 0.03
    }

    mutating func advance(_ seconds: Float, with orb: OrbMotion) {
        let motion = orb.uniforms.motion, time = orb.uniforms.time
        let user = orb.uniforms.userVoice[0], assistant = orb.uniforms.assistantVoice[0]
        silence = assistant > 0.08 ? 0 : silence + seconds
        notice(orb)
        feel(orb)
        since += seconds
        contentFor -= seconds
        looksFor -= seconds
        writesFor = orb.field == nil ? 0 : writesFor + seconds
        glanceIn -= seconds
        if glanceIn < 0 { look(orb) }

        var pose = pose(time: time, user: user * motion, assistant: assistant * motion)
        if let place = place(orb) { pose.look = place * 0.6 / max(1, length(place) * 0.7) }

        // The eyes go first, and the head follows.
        eyes.advance(seconds, to: pose.look, stiffness: 420, damping: 34)
        head.advance(seconds, to: SIMD3(pose.look * SIMD2(0.45, 0.42), pose.tip) * motion, stiffness: 95, damping: 15)
        turn(seconds, with: orb)
        let still = pose.look.x * 0.13 + pose.tip * 1.1 - orb.uniforms.tilt.x * 0.5
        lean.advance(seconds, to: SIMD2(still, pose.forward) * motion, stiffness: 70, damping: 10)
        let breath = 0.012 * sin(time * 1.55) * motion
        body.advance(
            seconds, to: SIMD2(pose.squash + breath - 0.65 * orb.uniforms.swell - 0.03 * assistant * motion, 0),
            stiffness: 190, damping: 13 + 14 * (1 - motion)
        )
        lids.advance(seconds, to: SIMD4(pose.lids, pose.low, pose.sorrow, pose.eyes * style.eyes.size), stiffness: 240, damping: 24)
        // They are heavy: they stay behind when the body moves.
        let drag = SIMD2(lean.velocity.x, -lean.velocity.x) * 0.9 + body.velocity.x * 1.1
        lobes.velocity -= drag * 6 * seconds * motion
        lobes.advance(seconds, to: pose.lobes, stiffness: 130, damping: 11 + 10 * (1 - motion))
        sad += ((feeling == .failed ? 1 : feeling == .lost ? 0.4 : 0) - sad) * (1 - exp(-4 * seconds))
        blinkIn -= seconds
        if blinkIn < 0 {
            blinkIn = chance() < 0.15 ? 0.32 : 2.4 + 3.2 * chance()
            blinkAge = 0
        }
        blinkAge += seconds
        let dye = style.colour.wool, soaked = 1 - exp(-6 * seconds)
        wool = wool.map { CharacterWool(base: mix($0.base, dye.base, t: soaked), shade: mix($0.shade, dye.shade, t: soaked)) } ?? dye
        show(voice: max(user, assistant), wool: wool!)
    }

    private mutating func chance() -> Float {
        chances += 1
        let product = sin(chances * 127.1 + 3.7) * 43758.5453
        return product - floor(product)
    }

    /// The user cuts it: it stops at once, blinks and looks at them.
    mutating func startle() {
        silence = 10
        blinkAge = 0
        (glance, glanceIn) = (SIMD2(0, 0), 1.2)
        body.velocity.x += 1.8
    }

    // MARK: What it feels

    private mutating func notice(_ orb: OrbMotion) {
        let threads = orb.knots.map(\.id)
        guard threads != known else { return }
        if let new = threads.first(where: { !known.contains($0) }) {
            newest = new
            looksFor = 1.4
        } else {
            contentFor = 1.2
            body.velocity += SIMD2(-1.6, 0.9 * orb.uniforms.motion)
        }
        known = threads
    }

    private mutating func feel(_ orb: OrbMotion) {
        let waits = orb.knots.contains(where: \.waits)
        let new: Feeling
        switch orb.mood {
        case .failed: new = .failed
        case .searching(let lost): new = lost ? .lost : .searching
        case _ where contentFor > 0: new = .content
        case .microphoneClosed, .microphoneOpen:
            if silence < 0.7 { new = .speaking }
            else if orb.acting { new = .thinking }
            else if orb.mood == .microphoneOpen { new = .listening }
            else { new = waits ? .waiting : .attentive }
        case .rest: new = waits ? .waiting : .resting
        }
        guard new != feeling else { return }
        switch new {
        case .listening, .speaking: body.velocity.x -= 0.8
        case .searching: body.velocity.x += 1.4
        default: break
        }
        (feeling, since, glanceIn) = (new, 0, 0.4)
    }

    private func pose(time: Float, user: Float, assistant: Float) -> Pose {
        switch feeling {
        case .resting:
            return Pose(lids: 0.28, sorrow: 0.26, squash: 0.01, look: glance * 0.8 - SIMD2(0, 0.04))
        case .searching:
            let scan = sin(since * 3.1)
            return Pose(
                lids: 0, eyes: 1.08, squash: -0.12, tip: 0.10 * scan, lobes: SIMD2(0.4 - 0.3 * scan, 0.4 + 0.3 * scan),
                look: SIMD2(0.75 * scan, 0.10 + 0.10 * sin(since * 6.2))
            )
        case .lost:
            return Pose(
                lids: 0.05, sorrow: 0.5, eyes: 1.05, squash: -0.02, lobes: SIMD2(0.15, 0.15),
                look: SIMD2(0.8 * sin(since * 4.2), 0.02)
            )
        case .attentive:
            return Pose(lids: 0.16, lobes: SIMD2(0.12, 0.12), look: glance * 0.5)
        case .listening:
            let up = 0.50 + 0.50 * user
            return Pose(
                lids: 0, eyes: 1.12, squash: -0.13, tip: 0.09, forward: 0.16, lobes: SIMD2(up, up * 0.80),
                look: SIMD2(0.05 + 0.04 * sin(time * 0.9), 0.02)
            )
        case .thinking:
            return Pose(
                lids: 0.22, low: 0.18, squash: -0.02, tip: -0.09, lobes: SIMD2(0.85, 0.10),
                look: SIMD2(-0.42 + 0.10 * sin(time * 0.8), 0.42 + 0.05 * sin(time * 1.3))
            )
        case .speaking:
            let up = 0.20 + 0.65 * assistant, sway = sin(time * 1.7)
            return Pose(
                lids: 0.06, low: 0.10, tip: 0.05 * sway, lobes: up * SIMD2(1 - 0.3 * sway, 1 + 0.3 * sway),
                look: glance * 0.35 + SIMD2(0, 0.03 + 0.06 * assistant)
            )
        case .waiting:
            return Pose(
                lids: 0.03, sorrow: 0.22, eyes: 1.08, tip: 0.05, lobes: SIMD2(0.2, looksAtWaiting ? 0.75 : 0.35),
                look: SIMD2(0, 0.05)
            )
        case .content:
            return Pose(lids: 0, low: 0.88, squash: -0.02, tip: 0.06, lobes: SIMD2(0.55, 0.55), look: SIMD2(0, 0.08))
        case .failed:
            return Pose(lids: 0.52, sorrow: 1, squash: 0.15, tip: -0.07, look: SIMD2(0.10, -0.34))
        }
    }

    // MARK: Where it looks

    private mutating func look(_ orb: OrbMotion) {
        let next: SIMD2<Float>
        if style.temper == .curious {
            let looksBack = chance() < 0.4, side: Float = chance() < 0.5 ? -1 : 1
            next = looksBack ? SIMD2(0, 0) : SIMD2(side * (0.4 + 0.5 * chance()), chance() * 0.5 - 0.2)
            watched = !looksBack && chance() < 0.4 ? orb.knots.dropFirst(Int(chance() * Float(orb.knots.count))).first?.id : nil
            glanceIn = 1 + 1.8 * chance()
        } else {
            next = chance() < 0.55 ? SIMD2(0, 0) : SIMD2(chance() - 0.5, chance() * 0.32 - 0.12)
            watched = nil
            glanceIn = 2.4 + 3.6 * chance()
        }
        // It often blinks when it looks elsewhere.
        if distance(next, glance) > 0.3, blinkIn > 0.5 { blinkIn = 0.04 }
        glance = next
    }

    /// What it looks at, in radiuses from the centre, or nil when nothing calls it.
    private func place(_ orb: OrbMotion) -> SIMD2<Float>? {
        if orb.finger != nil { return orb.uniforms.touch }
        let flights = orb.uniforms.flights
        let flight = [flights.0, flights.1, flights.2, flights.3].min { abs($0.z) < abs($1.z) }!
        if abs(flight.z) < OrbMotion.flightTime { return SIMD2(flight.x, flight.y) }
        if feeling == .searching || feeling == .lost || feeling == .failed { return nil }
        if looksFor > 0, let knot = orb.knots.first(where: { $0.id == newest }) { return knot.place }
        // It reads what the user writes, and looks up now and then.
        if let field = orb.field, writesFor.truncatingRemainder(dividingBy: 8) < 6.5 { return field }
        if feeling == .waiting { return looksAtWaiting ? orb.knots.first(where: \.waits)?.place : nil }
        return feeling == .resting || feeling == .attentive ? orb.knots.first { $0.id == watched }?.place : nil
    }

    /// It looks at the thread that waits, then at the user, and only now and then again.
    private var looksAtWaiting: Bool { since.truncatingRemainder(dividingBy: style.temper == .curious ? 5 : 10) < 1.8 }

    /// It goes around with the finger, and comes back to face the user.
    private mutating func turn(_ seconds: Float, with orb: OrbMotion) {
        let speed = orb.turning * orb.uniforms.motion
        if orb.finger != nil || abs(speed.x) > 2.5 {
            spin.value += SIMD2(speed.x, speed.y * 0.4 * max(0, 1 - abs(spin.value.y) / 0.5)) * seconds
            spin.velocity = SIMD2(speed.x, 0)
        } else {
            let around = (spin.value.x / (2 * .pi)).rounded() * 2 * .pi
            spin.advance(seconds, to: SIMD2(around, 0), stiffness: 60, damping: 11)
        }
    }

    // MARK: What is drawn

    private mutating func show(voice: Float, wool: CharacterWool) {
        let turned = simd_quatf(angle: head.value.x + spin.value.x, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -head.value.y - spin.value.y, axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: -head.value.z, axis: SIMD3(0, 0, 1))
        uniforms.turned = simd_float3x3(turned)
        uniforms.squash = body.value.x
        uniforms.hop = body.value.y
        uniforms.lean = lean.value
        uniforms.sad = sad
        uniforms.voice = voice
        uniforms.eyes = (eye(-1), eye(1))
        uniforms.lobes = (lobe(lobes.value.x), lobe(lobes.value.y))
        let grey = dot(wool.base, SIMD3(0.3, 0.55, 0.15)), pale = 0.62 * sad
        uniforms.base = SIMD4(mix(wool.base, SIMD3(repeating: grey * 0.8), t: pale), 1)
        uniforms.shade = SIMD4(wool.shade, 1)
        uniforms.tip = SIMD4(mix(SIMD3(1, 1, 1), SIMD3(repeating: grey), t: pale), 1)
    }

    private func eye(_ side: Float) -> CharacterEye {
        // It slides a little on the face before the head turns.
        let across = side * 0.34 + eyes.value.x * 0.22, up = 0.14 + eyes.value.y * 0.16
        let place = SIMD4(sin(across) * cos(up), sin(up), cos(across) * cos(up), 0.135 * lids.value.w)
        let blink = min(1, max(0, blinkAge < 0.09 ? blinkAge / 0.07 : 1 - (blinkAge - 0.09) / 0.13))
        return CharacterEye(place: place, lids: SIMD4(
            max(lids.value.x, blink * (1 - 0.6 * lids.value.y)), lids.value.y + 0.12 * blink, -0.75 * side * lids.value.z, 0.85
        ))
    }

    private func lobe(_ out: Float) -> SIMD3<Float> {
        SIMD3(0.56, 0.15 + 0.45 * out, 0.18 + 0.18 * out)
    }
}
