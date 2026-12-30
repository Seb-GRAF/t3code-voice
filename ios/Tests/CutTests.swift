// The user cuts the assistant: what stops, what is heard again and when, and what the captions
// keep. The words and their times are those of real calls (2026-12-30).

import XCTest
@testable import T3Voice

@MainActor
final class CutTests: XCTestCase {
    private var transport: FakeTransport!
    private var settings: AppSettings!
    private var call: FakeVoiceCall!
    private var controller: VoiceSessionController!
    private var now = Date(timeIntervalSince1970: 0)

    override func setUp() async throws {
        transport = FakeTransport()
        settings = newSettings()
        call = FakeVoiceCall()
        let connection = CompanionConnection(companionURL: URL(string: "https://voice.example.com")!, token: "device-token-1")
        controller = VoiceSessionController(
            client: CompanionClient(transport: transport, store: InMemoryConnectionStore(connection)),
            authenticator: FakeAuthenticator(),
            settings: settings,
            makeCall: { [unowned self] in call },
            feedback: FakeFeedback(),
            timeZone: "Europe/Paris",
            now: { [unowned self] in now },
            // The new connection works at once.
            sleep: { [unowned self] _ in await call.emit(.sessionStarted) }
        )
    }

    /// A live call whose assistant says "Le panier est réparé. Le total".
    private func startAnswer() async {
        transport.responses = [response(201, json: #"{"sessionId":"s1","sdp":"v=0 answer"}"#)] + Array(repeating: response(204), count: 9)
        await controller.start()
        await call.emit(.sessionStarted)
        await call.emit(.word(.assistant, " Le panier", start: 600, end: 800))
        await call.emit(.transcript(.started(turn: "a1", .assistant, " Le panier")))
        await say(" est réparé.", from: 800, in: "a1")
        await say(" Le total", from: 1_600, in: "a1")
    }

    private func say(_ text: String, from start: Int, in turn: String) async {
        await call.emit(.word(.assistant, text, start: start, end: start + 200))
        await call.emit(.transcript(.words(turn: turn, text)))
    }

    private var told: [String] {
        transport.requests.compactMap { transport.jsonBody(of: $0)?["type"] }
    }

    // MARK: What cuts it

    func testATapCutsTheAssistantAndOpensTheMicrophone() async {
        await startAnswer()

        await controller.tap()

        XCTAssertTrue(call.silenced)
        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertEqual(controller.cuts, 1)
        XCTAssertEqual(told.suffix(2), ["cut", "unmute"])
    }

    func testAFingerOnTheOrbCutsTheAssistantInPushToTalk() async {
        settings.microphone = .hold
        await startAnswer()

        await controller.hold(true)

        XCTAssertTrue(call.silenced)
        XCTAssertEqual(controller.state, .live(muted: false))
    }

    func testWithAnOpenMicrophoneATapOnlyCutsAndTheNextOneClosesTheMicrophone() async {
        settings.microphone = .open
        await startAnswer()

        await controller.tap()
        XCTAssertTrue(call.silenced)
        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertEqual(told.last, "cut")

        await controller.tap()
        XCTAssertEqual(controller.state, .live(muted: true))
    }

    func testTheAirPodsStemCutsTheAssistant() async {
        await startAnswer()

        await call.emit(.headsetMuteChanged(muted: false))

        XCTAssertTrue(call.silenced)
    }

    func testATypedMessageCutsTheAssistantAndWaitsForItsOwnAnswer() async {
        await startAnswer()

        _ = await controller.say("Et le blog ?")

        XCTAssertTrue(call.silenced)
        XCTAssertTrue(controller.answerDue)
        XCTAssertEqual(controller.captions.turns.map(\.text), ["Le panier est réparé. Le total…", "Et le blog ?"])
        // The end of the answer that was cut is not the start of the new one.
        await call.emit(.assistantSpeaks)
        XCTAssertTrue(controller.answerDue)
    }

    func testAVoiceWithoutWordsIsCutToo() async {
        // The voice engine sometimes goes on without telling what it says.
        await startAnswer()
        now += 5
        call.assistantLevel = 0.4
        _ = controller.levels()

        await controller.tap()

        XCTAssertTrue(call.silenced)
    }

    func testOnceTheAssistantIsSilentATapOnlyOpensTheMicrophone() async {
        await startAnswer()
        now += 1

        await controller.tap()

        XCTAssertFalse(call.silenced)
        XCTAssertEqual(controller.cuts, 0)
        XCTAssertEqual(told.last, "unmute")
    }

    // MARK: What is heard again

    func testTheRestOfTheAnswerStaysSilentAndTheAnswerToTheUserIsHeardFromItsFirstWord() async {
        await startAnswer()
        await controller.tap()

        await say(" se mettait", from: 1_800, in: "a1")
        await say(" trop tôt,", from: 2_600, in: "a1")
        // Its request to stop, then the state of the tasks.
        await call.emit(.assistantLearns)
        await call.emit(.word(.user, " Combien", start: 3_200, end: 3_400))
        await say(" avant", from: 3_200, in: "a1")
        XCTAssertTrue(call.silenced)

        await call.emit(.word(.assistant, " Aucune", start: 4_000, end: 4_200))

        XCTAssertFalse(call.silenced)
    }

    func testItDoesNotStartAgainByItself() async {
        await startAnswer()
        await controller.tap()

        // It went on 2 s after it stopped, though the user said nothing.
        await say(" Maintenant, la page", from: 9_000, in: "a1")
        XCTAssertTrue(call.silenced)
    }

    func testWhatTheCompanionHasToSayIsHeardFromItsFirstWord() async {
        await startAnswer()
        await controller.tap()
        now += 1
        await call.emit(.assistantLearns)
        await call.emit(.word(.assistant, " D’accord.", start: 3_000, end: 3_200))
        XCTAssertTrue(call.silenced)

        now += 3
        await call.emit(.assistantLearns)
        XCTAssertTrue(call.silenced)
        await call.emit(.word(.assistant, " Le blog", start: 5_800, end: 6_000))

        XCTAssertFalse(call.silenced)
    }

    func testAnAnswerWhoseStartWasMissedIsHeardFromItsTurn() async {
        await startAnswer()
        await controller.tap()
        await call.emit(.word(.user, " Stop.", start: 2_000, end: 2_200))
        await call.emit(.word(.assistant, " D’accord", start: 2_200, end: 2_400))
        XCTAssertTrue(call.silenced)

        await call.emit(.transcript(.started(turn: "a2", .assistant, " D’accord")))

        XCTAssertFalse(call.silenced)
    }

    func testAnAnswerThatFollowsTheEndOfTheCutTurnWithoutAGapIsHeardFromItsFirstWord() async {
        await startAnswer()
        await controller.tap()
        await say(" disparaissaient.", from: 1_800, in: "a1")

        // The voice model answers the request to stop and the user in one breath.
        await call.emit(.word(.user, " Combien", start: 2_000, end: 2_200))
        await call.emit(.transcript(.done(turn: "a1", .assistant, " Le panier est réparé. Le total disparaissaient.")))
        await call.emit(.word(.assistant, " D’accord", start: 2_200, end: 2_400))

        XCTAssertFalse(call.silenced)
    }

    func testAnAnswerCutBeforeThePreviousTurnEndsStaysSilent() async {
        await startAnswer()
        await call.emit(.word(.assistant, " Le blog", start: 2_800, end: 3_000))
        await call.emit(.word(.assistant, " aussi,", start: 3_000, end: 3_200))
        await controller.tap()
        await call.emit(.transcript(.done(turn: "a1", .assistant, " Le panier est réparé. Le total est bon.")))
        await call.emit(.word(.user, " Combien", start: 3_200, end: 3_400))

        await call.emit(.word(.assistant, " il", start: 3_200, end: 3_400))
        await call.emit(.transcript(.started(turn: "a2", .assistant, " Le blog aussi, il")))
        await say(" est", from: 3_400, in: "a2")

        XCTAssertTrue(call.silenced)
        XCTAssertEqual(controller.captions.turns.map(\.text), [" Le panier est réparé. Le total est bon.", "Le blog aussi…"])
    }

    func testACallThatComesBackIsHeard() async {
        await startAnswer()
        await controller.tap()
        transport.responses = [response(201, json: #"{"sessionId":"s2","sdp":"v=0 answer"}"#), response(204)]

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.silenced)
    }

    // MARK: What the captions keep

    func testTheCaptionsKeepWhatWasHeardAndTheNextAnswer() async {
        await startAnswer()
        await controller.tap()

        await say(" se mettait", from: 1_800, in: "a1")
        await call.emit(.transcript(.done(turn: "a1", .assistant, " Le panier est réparé. Le total se mettait")))
        await call.emit(.word(.user, " Combien ?", start: 3_200, end: 3_400))
        await call.emit(.transcript(.started(turn: "u1", .user, " Combien ?")))
        await call.emit(.word(.assistant, " Aucune", start: 4_000, end: 4_200))
        await call.emit(.transcript(.started(turn: "a2", .assistant, " Aucune")))

        XCTAssertEqual(controller.captions.turns.map(\.text), ["Le panier est réparé. Le total…", " Combien ?", " Aucune"])
    }

    func testAnAnswerTheUserSpeaksOverIsCutInItsOwnCaption() async {
        settings.microphone = .open
        await startAnswer()
        await call.emit(.transcript(.started(turn: "u1", .user, " Attends")))
        await say(" se mettait", from: 1_800, in: "a1")

        await controller.tap()
        await say(" trop tôt,", from: 2_600, in: "a1")

        XCTAssertEqual(controller.captions.turns.map(\.text), ["Le panier est réparé. Le total se mettait…", " Attends"])
    }

    func testAnAnswerInTheTurnThatWasCutHasItsOwnCaption() async {
        await startAnswer()
        await controller.tap()
        await say(" D’accord.", from: 3_000, in: "a1")

        now += 4
        await call.emit(.assistantLearns)
        await say(" Le blog", from: 5_800, in: "a1")
        await say(" est en ligne.", from: 6_000, in: "a1")
        await call.emit(.transcript(.done(turn: "a1", .assistant, " Le panier est réparé. Le total D’accord. Le blog est en ligne.")))

        XCTAssertEqual(controller.captions.turns.map(\.text), ["Le panier est réparé. Le total…", " Le blog est en ligne."])
        XCTAssertNil(controller.captions.speaker)
    }

    func testAnAnswerCutBeforeItsTurnCameKeepsItsWords() async {
        await startAnswer()
        await call.emit(.transcript(.done(turn: "a1", .assistant, " Le panier est réparé. Le total est bon.")))
        await call.emit(.word(.assistant, " Le blog", start: 9_000, end: 9_200))
        await call.emit(.word(.assistant, " aussi,", start: 9_200, end: 9_400))

        await controller.tap()
        await call.emit(.transcript(.started(turn: "a2", .assistant, " Le blog aussi, il")))

        XCTAssertEqual(controller.captions.turns.map(\.text), [" Le panier est réparé. Le total est bon.", "Le blog aussi…"])
    }
}
