// How the orb goes from one state to the next, frame after frame.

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

    func testAClosedMicrophoneShowsNoVoice() {
        motion.mood = .microphoneClosed
        motion.levels.user = 0.9
        XCTAssertTrue(run(1).allSatisfy { $0.userVoice == SIMD32() && $0.user == 0 })
    }

    func testTheBallBeatsWhenNewsArrivesAndNotWhenAMessageLeaves() {
        motion.fly(OrbFlight(place: SIMD2(0, -2), leaves: true, isUser: true))
        XCTAssertTrue(run(1).allSatisfy { $0.flash == 0 })

        motion.fly(OrbFlight(place: SIMD2(0, -2), leaves: false, isUser: false))
        XCTAssertEqual(run(0.4).last!.flash, 0)
        XCTAssertGreaterThan(run(0.2).map(\.flash).max()!, 0.3)
    }

    func testReduceMotionKeepsTheBallWound() {
        motion.reduceMotion = true
        motion.mood = .searching(lost: false)
        XCTAssertTrue(run(2).allSatisfy { $0.unwind == 0 })
    }
}
