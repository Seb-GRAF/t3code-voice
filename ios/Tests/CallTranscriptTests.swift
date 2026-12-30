// What the voice engine's data channel says, and the captions it makes.

import XCTest
@testable import T3Voice

@MainActor
final class CallTranscriptTests: XCTestCase {
    private var reader = CallMessageReader()

    private func read(_ json: String) -> [VoiceCallEvent] {
        reader.read(Data(json.utf8))
    }

    func testATurnGivesItsWordsAndTellsTheAssistantFromTheUser() {
        XCTAssertEqual(
            read(#"{"type":"turn.created","turn":{"id":"u1","role":"user","transcript":"Où"}}"#),
            [.userSpeaks, .transcript(.started(turn: "u1", .user, "Où"))]
        )
        XCTAssertEqual(
            read(#"{"type":"turn.delta","turn_id":"u1","delta":" en est"}"#),
            [.transcript(.words(turn: "u1", " en est"))]
        )
        XCTAssertEqual(
            read(#"{"type":"turn.created","turn":{"id":"a1","role":"assistant","transcript":"Le"}}"#),
            [.assistantSpeaks, .transcript(.started(turn: "a1", .assistant, "Le"))]
        )
        XCTAssertEqual(
            read(#"{"type":"turn.delta","turn_id":"a1","delta":" menu"}"#),
            [.assistantSpeaks, .transcript(.words(turn: "a1", " menu"))]
        )
        XCTAssertEqual(
            read(#"{"type":"turn.done","turn":{"id":"a1","role":"assistant","transcript":"Le menu avance."}}"#),
            [.transcript(.done(turn: "a1", .assistant, "Le menu avance."))]
        )
    }

    func testAWordSaysWhenItIsSaidAndANoiseIsNone() {
        XCTAssertEqual(
            read(#"{"type":"output_transcript.added","start_ms":1200,"end_ms":1400,"item":{"id":"i1","type":"output_transcript","text":" Le panier"}}"#),
            [.word(.assistant, " Le panier", start: 1200, end: 1400)]
        )
        XCTAssertEqual(
            read(#"{"type":"input_transcript.added","start_ms":5600,"end_ms":5800,"item":{"id":"i2","type":"input_transcript","text":"Comb"}}"#),
            [.word(.user, "Comb", start: 5600, end: 5800)]
        )
        XCTAssertEqual(read(#"{"type":"input_transcript.added","start_ms":1,"end_ms":2,"item":{"id":"i3","text":" "}}"#), [])
    }

    func testOtherMessagesSayWhatTheAssistantDoesOrNothing() {
        XCTAssertEqual(read(#"{"type":"delegation.created"}"#), [.assistantActs])
        XCTAssertEqual(read(#"{"type":"session.context.appended"}"#), [.assistantLearns])
        XCTAssertEqual(read(#"{"type":"some.newer.message"}"#), [])
        XCTAssertEqual(read("not json"), [])
    }

    func testCaptionsGrowAndTheWholeTextReplacesTheWordsHeard() {
        let captions = Captions()

        captions.read(.started(turn: "u1", .user, "Où"))
        captions.read(.words(turn: "u1", " en é"))
        XCTAssertEqual(captions.last, .init(id: "u1", speaker: .user, text: "Où en é", open: true))
        XCTAssertEqual(captions.speaker, .user)

        captions.read(.done(turn: "u1", .user, "Où en est le menu ?"))
        XCTAssertEqual(captions.last, .init(id: "u1", speaker: .user, text: "Où en est le menu ?", open: false))
        XCTAssertNil(captions.speaker)
    }

    func testTwoAnswersInOneTurnHaveASpaceBetweenThem() {
        let captions = Captions()
        captions.read(.started(turn: "a1", .assistant, "D’accord."))
        captions.read(.words(turn: "a1", "Quatre"))
        XCTAssertEqual(captions.last?.text, "D’accord. Quatre")

        captions.read(.done(turn: "a1", .assistant, "D’accord.Quatre."))
        XCTAssertEqual(captions.last?.text, "D’accord. Quatre.")
    }

    func testAThreadIsNamedOnceUnderTheWordsThatAreAboutIt() {
        let captions = Captions()
        captions.name(thread: "menu")
        captions.read(.started(turn: "a1", .assistant, "Je regarde."))
        captions.name(thread: "menu")
        captions.read(.started(turn: "a2", .assistant, "Il est prêt."))
        captions.name(thread: "menu")
        captions.name(thread: "police")

        XCTAssertEqual(captions.turns.map(\.threads), [["menu"], ["police"]])
        XCTAssertEqual(captions.named, ["menu", "police"])
    }

    func testEachLetterDriesByItselfEvenWhenNothingFollows() {
        var ink = FreshInk()
        let start = Date(timeIntervalSince1970: 0)
        ink.take(4, at: start)
        XCTAssertEqual(ink.dryness(of: 0, at: start), 0)
        XCTAssertGreaterThan(ink.dryness(of: 0, at: start + 0.1), ink.dryness(of: 3, at: start + 0.1))
        XCTAssertEqual(ink.dryness(of: 3, at: start + 0.35), 1)

        // The next word comes while the first one still dries.
        ink.take(10, at: start + 0.1)
        XCTAssertEqual(ink.dryness(of: 4, at: start + 0.1), 0)
        XCTAssertEqual(ink.dryness(of: 3, at: start + 0.35), 1)
        XCTAssertLessThan(ink.dryness(of: 9, at: start + 0.35), 1)
    }

    func testALongPieceOfTextIsDryInHalfASecondAndIsNotDrawnAgain() {
        var ink = FreshInk()
        let start = Date(timeIntervalSince1970: 0)
        ink.take(400, at: start)
        XCTAssertEqual(ink.dryness(of: 399, at: start + 0.5), 1)
        XCTAssertLessThanOrEqual(ink.frames.last!, start + 0.5)
    }

    func testANoiseLeavesNoCaption() {
        let captions = Captions()
        captions.read(.started(turn: "a1", .assistant, "Je regarde."))

        captions.read(.started(turn: "u1", .user, " "))
        captions.read(.done(turn: "u1", .user, " "))

        XCTAssertEqual(captions.turns.map(\.id), ["a1"])
    }

    // MARK: Levels

    func testALevelComesFromTheSoundAddedSinceTheLastReading() {
        var meter = VoiceMeter()
        // Ten seconds of loud voice before the first reading say nothing about now.
        meter.read(energy: 0.5, seconds: 10)
        XCTAssertEqual(meter.level, 0)

        meter.read(energy: 0.5, seconds: 10.05)
        XCTAssertEqual(meter.level, 0)
        // -30 dB, a calm voice.
        meter.read(energy: 0.5 + 0.05 * 0.001, seconds: 10.10)
        XCTAssertEqual(meter.level, 18.0 / 34, accuracy: 0.01)
        // -6 dB.
        meter.read(energy: 0.6, seconds: 10.15)
        XCTAssertEqual(meter.level, 1)
    }

    func testANewConnectionStartsTheMeterAgain() {
        var meter = VoiceMeter()
        meter.read(energy: 0.5, seconds: 10)

        meter.read(energy: 0, seconds: 0.05)
        meter.read(energy: 0.05 * 0.001, seconds: 0.10)

        XCTAssertEqual(meter.level, 18.0 / 34, accuracy: 0.01)
    }
}
