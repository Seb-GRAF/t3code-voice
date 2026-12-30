// How the orb goes from one state to the next, frame after frame.

import simd
import XCTest
@testable import T3Voice

final class OrbMotionTests: XCTestCase {
    private var motion = OrbMotion()

    /// Moves the orb at 120 frames a second, and returns what it was at each frame.
    @discardableResult
    private func run(_ seconds: Float) -> [OrbUniforms] {
        (0..<Int(seconds * 120)).map { _ in
            motion.advance(1 / 120, size: SIMD2(800, 800), dark: true)
            return motion.uniforms
        }
    }

    func testACallUnwindsTheBallAndTheBeatComesOnceItIsWoundAgain() {
        motion.mood = .searching(lost: false)
        let tight = run(0.09)
        XCTAssertLessThan(tight.last!.swell, tight.first!.swell)
        XCTAssertEqual(tight.last!.unwind, 0)
        XCTAssertEqual(run(1).last!.unwind, 1)

        motion.mood = .microphoneClosed
        let frames = run(1)
        let wound = frames.firstIndex { $0.unwind == 0 }!
        XCTAssertTrue(frames[..<wound].allSatisfy { $0.flash == 0 })
        XCTAssertGreaterThan(frames[wound + 1].flash, 0.9)
    }

    func testAChangeInTheMiddleOfAnotherOneNeverJumps() {
        var frames = run(0.5)
        for mood in [OrbMood.searching(lost: false), .rest, .searching(lost: false), .microphoneClosed, .microphoneOpen, .failed] {
            motion.mood = mood
            motion.acting = mood == .microphoneOpen
            frames += run(0.3)
        }

        for (one, next) in zip(frames, frames.dropFirst()) {
            for value in [\OrbUniforms.unwind, \.user, \.assistant, \.acting, \.slack, \.swell] {
                XCTAssertLessThan(abs(next[keyPath: value] - one[keyPath: value]), 0.06)
            }
        }
    }

    func testTheThreadsAreBackBeforeTheBeatOfAnAnswer() {
        motion.mood = .microphoneClosed
        motion.acting = true
        run(2)
        XCTAssertEqual(motion.uniforms.acting, 1)

        motion.acting = false
        let frames = run(0.5)
        XCTAssertGreaterThan(frames.first { $0.acting == 0 }!.flash, 0.9)
    }

    func testTheOrbAsksForFewFramesOnlyWhenNothingHappens() {
        run(1)
        XCTAssertEqual(motion.pace, .calm)

        motion.mood = .microphoneOpen
        run(3)
        XCTAssertEqual(motion.pace, .awake)

        motion.levels.user = 0.7
        run(0.1)
        XCTAssertEqual(motion.pace, .lively)

        motion.levels.user = 0
        run(3)
        motion.press(at: SIMD2(0, 0))
        XCTAssertEqual(motion.pace, .lively)
        motion.letGo()
        run(3)
        XCTAssertEqual(motion.pace, .awake)
    }

    func testTheThreadsThatSwayAroundTheOrbDoNotKeepItAwake() {
        motion.threads = [OrbThread(id: "a", waits: true), OrbThread(id: "b", waits: false), OrbThread(id: "c", waits: false)]
        run(5)
        for _ in 0..<60 {
            run(1)
            XCTAssertEqual(motion.pace, .calm)
        }
    }

    func testAClosedMicrophoneShowsNoVoice() {
        motion.mood = .microphoneClosed
        motion.levels.user = 0.9
        XCTAssertTrue(run(1).allSatisfy { $0.userVoice == SIMD32() && $0.user == 0 })
    }

    func testTheBallBeatsWhenNewsArrivesAndNotWhenAMessageLeaves() {
        motion.fly(OrbFlight(thread: nil, place: SIMD2(0, -2), leaves: true, isUser: true))
        XCTAssertTrue(run(1).allSatisfy { $0.flash == 0 })

        motion.fly(OrbFlight(thread: nil, place: SIMD2(0, -2), leaves: false, isUser: false))
        XCTAssertEqual(run(0.4).last!.flash, 0)
        XCTAssertGreaterThan(run(0.2).map(\.flash).max()!, 0.3)
    }

    func testAThreadThatStartsToWaitGoesToTheFirstFreePlaceAndTheOthersStay() {
        motion.threads = [OrbThread(id: "a", waits: true), OrbThread(id: "b", waits: false), OrbThread(id: "c", waits: false)]
        run(3)
        let before = motion.knots.map(\.place)

        motion.threads = [OrbThread(id: "a", waits: true), OrbThread(id: "c", waits: true), OrbThread(id: "b", waits: false)]
        run(3)

        let after = motion.knots.map(\.place)
        XCTAssertLessThan(simd_distance(before[0], after[0]), 0.3)
        XCTAssertLessThan(simd_distance(before[1], after[1]), 0.3)
        XCTAssertGreaterThan(simd_distance(before[2], after[2]), 1)
        XCTAssertEqual(motion.knots[2].warmth, 1, accuracy: 0.01)
    }

    func testTheBallWindsInAThreadThatIsOverAndBeatsOnceItIsThere() {
        motion.threads = [OrbThread(id: "a", waits: false)]
        run(2)

        motion.threads = []
        motion.fly(OrbFlight(thread: "a", place: SIMD2(0, -2), leaves: false, isUser: false))
        XCTAssertNil(motion.knot(at: motion.knots[0].place, within: 0.1))
        let frames = run(1)

        XCTAssertTrue(motion.knots.isEmpty)
        XCTAssertEqual(frames[5].flash, 0)
        // Once: the news came with the knot.
        XCTAssertEqual(zip(frames, frames.dropFirst()).filter { $1.flash > $0.flash }.count, 1)
    }

    func testABallThatTheFingerLeavesGoesOnTurningThenStops() {
        motion.press(at: SIMD2(0, 0))
        for step in 1...20 {
            motion.drag(to: SIMD2(0, 0), distance: SIMD2(0.05 * Float(step), 0), step: SIMD2(0.05, 0))
            run(1 / 120)
        }
        motion.letGo()

        let turned = motion.turns
        run(1)
        XCTAssertGreaterThan(motion.turns, turned + 0.5)
        run(5)
        XCTAssertEqual(motion.pace, .calm)
    }

    func testAFingerOnAFrameThatTakesNoTimeDoesNotLoseTheBall() {
        motion.press(at: SIMD2(0, 0))
        motion.advance(0, size: SIMD2(800, 800), dark: true)
        run(0.1)
        XCTAssertEqual(motion.turns, 0)
    }

    func testReduceMotionKeepsTheBallWound() {
        motion.reduceMotion = true
        motion.mood = .searching(lost: false)
        XCTAssertTrue(run(2).allSatisfy { $0.unwind == 0 })
    }

    func testTheCharacterListensToTheUserWhateverWaits() {
        motion.threads = [OrbThread(id: "a", waits: true)]
        motion.mood = .microphoneClosed
        run(1)
        XCTAssertEqual(motion.character.feeling, .waiting)

        motion.mood = .microphoneOpen
        run(1)
        XCTAssertEqual(motion.character.feeling, .listening)
    }

    func testTheCharacterAsksForMoreFramesOnlyWhileItLooksOrBlinks() {
        run(2)
        let frames = (0..<60 * 120).map { _ in
            run(1 / 120)
            return motion.character.isStill
        }
        let still = frames.filter { $0 }.count
        XCTAssertGreaterThan(still, frames.count / 2)
        XCTAssertLessThan(still, frames.count)
    }

    func testTheCharacterGoesAroundWithTheFingerThenFacesTheUserAgain() {
        motion.press(at: SIMD2(0, 0))
        for step in 1...20 {
            motion.drag(to: SIMD2(0, 0), distance: SIMD2(0.15 * Float(step), 0), step: SIMD2(0.15, 0))
            run(1 / 120)
        }
        XCTAssertLessThan(motion.character.uniforms.turned.columns.2.z, 0)

        motion.letGo()
        run(6)
        XCTAssertGreaterThan(motion.character.uniforms.turned.columns.2.z, 0.9)
    }
}
