// A voice conversation from "Parler" to its end, through the session controller with a fake
// Face ID, a fake WebRTC call and a fake network: the states the user sees, what is sent to
// the companion, and when the microphone is closed.

import XCTest
@testable import T3Voice

@MainActor
final class VoiceSessionControllerTests: XCTestCase {
    private let paired = CompanionConnection(
        companionURL: URL(string: "https://voice.example.com")!,
        token: "device-token-1"
    )
    private let opened = response(201, json: #"{"sessionId":"s1","sdp":"v=0 answer"}"#)

    private var transport: FakeTransport!
    private var store: InMemoryConnectionStore!
    private var authenticator: FakeAuthenticator!
    private var settings: AppSettings!
    private var calls: [FakeVoiceCall] = []
    private var feedback: FakeFeedback!
    private var controller: VoiceSessionController!
    private var now = Date(timeIntervalSince1970: 0)
    /// What happens while the controller waits, by the number of the wait.
    private var duringWait: [Int: () async -> Void] = [:]
    private var waits = 0

    override func setUp() async throws {
        transport = FakeTransport()
        store = InMemoryConnectionStore(paired)
        authenticator = FakeAuthenticator()
        settings = newSettings()
        calls = []
        feedback = FakeFeedback()
        controller = makeController()
    }

    private var call: FakeVoiceCall { calls[0] }

    private func startLiveSession() async {
        transport.responses = [opened, response(204)]
        await controller.start()
        await call.emit(.sessionStarted)
    }

    // MARK: Starting

    func testAfterFaceIDTheOfferGoesToTheCompanionAndTheSessionIsLiveOnceItStarted() async throws {
        transport.responses = [opened, response(204)]

        await controller.start()

        XCTAssertEqual(controller.state, .connecting)
        XCTAssertEqual(call.acceptedAnswer, "v=0 answer")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions"))
        XCTAssertEqual(transport.jsonBody(of: request), ["sdp": "v=0 offer", "timeZone": "Europe/Paris"])

        await call.emit(.sessionStarted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(feedback.shown, [.authenticating, .connecting, .live(muted: true)])
        let event = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(event.url, URL(string: "https://voice.example.com/sessions/s1/events"))
        XCTAssertEqual(transport.jsonBody(of: event), ["type": "connected"])
    }

    func testWithoutFaceIDNothingStarts() async {
        authenticator.allows = false

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(feedback.shown, [.authenticating, .idle])
    }

    func testWithoutPairingNeitherFaceIDNorTheMicrophoneIsAsked() async {
        store.connection = nil

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(authenticator.askCount, 0)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertTrue(feedback.shown.isEmpty)
    }

    func testEveryStartAsksForFaceIDAgain() async {
        await startLiveSession()
        await controller.end()
        transport.responses = [opened]

        await controller.start()

        XCTAssertEqual(authenticator.askCount, 2)
    }

    func testWithFaceIDOffACallStartsAtOnce() async {
        settings.asksFaceID = false

        await startLiveSession()

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(authenticator.askCount, 0)
        XCTAssertEqual(feedback.shown, [.connecting, .live(muted: true)])
    }

    func testTurningFaceIDOffNeedsFaceIDAndTurningItOnDoesNot() async {
        authenticator.allows = false
        await controller.setAsksFaceID(false)
        XCTAssertTrue(settings.asksFaceID)

        authenticator.allows = true
        await controller.setAsksFaceID(false)
        XCTAssertFalse(settings.asksFaceID)
        XCTAssertEqual(authenticator.askCount, 2)

        await controller.setAsksFaceID(true)
        XCTAssertTrue(settings.asksFaceID)
        XCTAssertEqual(authenticator.askCount, 2)
    }

    func testStartingAgainDuringASessionDoesNothing() async {
        await startLiveSession()

        await controller.start()

        XCTAssertEqual(authenticator.askCount, 1)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(controller.state, .live(muted: true))
    }

    func testARefusedMicrophoneSendsNothingAndSaysWhy() async {
        controller = makeController(callStartError: VoiceCallError.microphoneDenied)

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.lastFailure, .microphoneDenied)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertTrue(call.hungUp)
    }

    func testWithoutEnoughQuotaTheStartSaysWhy() async {
        let failure = SessionFailure.companion(.voiceUnavailable(CallProblem(reason: .quota, backAt: nil)))
        transport.responses = [response(503, json: #"{"error":"voice_unavailable","reason":"quota","backAt":null}"#)]

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.lastFailure, failure)
        XCTAssertTrue(call.hungUp)
        XCTAssertEqual(feedback.shown, [.authenticating, .connecting, .ending(.error(failure)), .idle])
    }

    func testAnUnexpectedAnswerOfTheCompanionGivesItsStatus() async {
        // A companion too old for voice sessions answers 404: it is there, but says no.
        transport.responses = [response(404)]

        await controller.start()

        XCTAssertEqual(controller.lastFailure, .companion(.unexpected(status: 404)))
    }

    func testAnAnswerTheCallCannotApplyClosesTheSessionOnTheCompanion() async throws {
        controller = makeController(acceptError: VoiceCallError.failed)
        transport.responses = [opened, response(204)]

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.lastFailure, .callFailed)
        let delete = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(delete.httpMethod, "DELETE")
        XCTAssertEqual(delete.url, URL(string: "https://voice.example.com/sessions/s1"))
    }

    func testOverTheDailyBudgetTheStartSaysWhy() async {
        transport.responses = [response(403, json: #"{"error":"budget_reached"}"#)]

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.lastFailure, .companion(.budgetReached))
        XCTAssertTrue(call.hungUp)
    }

    func testANewStartForgetsThePreviousFailure() async {
        transport.responses = [response(503, json: #"{"error":"voice_unavailable"}"#)]
        await controller.start()
        transport.responses = [opened]

        await controller.start()

        XCTAssertNil(controller.lastFailure)
    }

    // MARK: Microphone

    func testTheMicrophoneIsClosedWhenTheSessionStarts() async {
        await startLiveSession()

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
        XCTAssertEqual(feedback.sounds, [.start])
        // The companion knows that every session starts this way.
        XCTAssertEqual(transport.requests.map { transport.jsonBody(of: $0)?["type"] }, [nil, "connected"])
    }

    func testAPressOpensTheMicrophoneAndTellsTheCompanion() async throws {
        await startLiveSession()
        transport.responses = [response(204)]

        await controller.toggleMute()

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
        let request = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions/s1/events"))
        XCTAssertEqual(transport.jsonBody(of: request), ["type": "unmute"])
        XCTAssertEqual(feedback.shown.last, .live(muted: false))
        XCTAssertEqual(feedback.sounds, [.start, .microphoneOpen])
    }

    func testASecondPressClosesTheMicrophone() async {
        await startLiveSession()
        transport.responses = [response(204), response(204)]

        await controller.toggleMute()
        await controller.toggleMute()

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
        XCTAssertEqual(transport.requests.suffix(2).map { transport.jsonBody(of: $0) }, [["type": "unmute"], ["type": "mute"]])
        XCTAssertEqual(feedback.sounds, [.start, .microphoneOpen, .microphoneClosed])
    }

    func testTheMicrophoneStaysOpenWhileTheAssistantAnswersAndActs() async {
        await startLiveSession()
        await controller.toggleMute()

        await call.emit(.userSpeaks)
        await call.emit(.assistantActs)
        await call.emit(.assistantSpeaks)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
    }

    func testAPressWorksEvenWhenTheCompanionDoesNotAnswer() async {
        // The microphone is what matters: the companion only counts the muted time as silence.
        await startLiveSession()
        transport.responses = []

        await controller.toggleMute()

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
    }

    func testRemovingTheAirPodsClosesTheMicrophoneInsteadOfSwitchingToThePhone() async throws {
        await startLiveSession()
        transport.responses = [response(204), response(204)]
        await controller.toggleMute()

        await call.emit(.headsetLost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
        XCTAssertEqual(transport.jsonBody(of: try XCTUnwrap(transport.requests.last)), ["type": "mute"])
    }

    func testRemovingTheAirPodsWhileTheMicrophoneIsClosedChangesNothing() async {
        await startLiveSession()
        let sent = transport.requests.count

        await call.emit(.headsetLost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(transport.requests.count, sent)
        XCTAssertEqual(feedback.sounds, [.start])
    }

    func testTheAirPodsStemOpensAndClosesTheMicrophoneWithTheSoundOfIOSOnly() async {
        await startLiveSession()
        transport.responses = [response(204), response(204)]

        await call.emit(.headsetMuteChanged(muted: false))
        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)

        await call.emit(.headsetMuteChanged(muted: true))
        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
        XCTAssertEqual(feedback.sounds, [.start])
    }

    func testOverMusicTwoPressesInARowOnTheStemOpenTheMicrophoneAndAPauseDoesNot() async {
        transport.responses = [opened, response(204), response(204)]
        await controller.start()
        call.hasHeadset = true
        await call.emit(.sessionStarted)

        await call.emit(.musicToggled)
        now += 60
        await call.emit(.musicToggled)
        XCTAssertEqual(controller.state, .live(muted: true))

        now += 1
        await call.emit(.musicToggled)
        XCTAssertEqual(controller.state, .live(muted: false))
    }

    func testTheMicrophoneOpenedByTheCallWordClosesOnceTheUserIsSilent() async {
        await startLiveSession()
        duringWait[1] = { [unowned self] in
            while controller.state == .live(muted: true) { await Task.yield() }
            now += 2
            await call.emit(.talks)
        }
        duringWait[2] = { [unowned self] in
            now += 1
            await call.emit(.talks)
        }
        duringWait[3] = { [unowned self] in XCTAssertEqual(controller.state, .live(muted: false)) }

        await call.emit(.called)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(feedback.sounds, [.start, .microphoneOpen, .microphoneClosed])
    }

    func testTheMicrophoneOpenedByAPressStaysOpenWhenTheUserIsSilent() async {
        await startLiveSession()
        await controller.toggleMute()

        await call.emit(.called)
        await call.emit(.talks)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertEqual(waits, 0)
    }

    func testAMicrophoneOpenedByTheCallWordIsClosedWhenTheConnectionComesBack() async {
        await startLiveSession()
        duringWait[1] = { [unowned self] in
            while controller.state == .live(muted: true) { await Task.yield() }
            await call.emit(.dropped)
        }

        await call.emit(.called)
        await call.emit(.recovered)

        XCTAssertEqual(controller.state, .live(muted: true))
    }

    func testAPressBeforeTheSessionIsLiveDoesNothing() async {
        transport.responses = [opened, response(204)]
        await controller.start()

        await controller.toggleMute()
        await call.emit(.headsetMuteChanged(muted: false))

        XCTAssertEqual(controller.state, .connecting)
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["POST"])

        await call.emit(.sessionStarted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
    }

    func testTheEndButtonWorksWhileTheMicrophoneIsOpen() async throws {
        await startLiveSession()
        transport.responses = [response(204), response(204)]
        await controller.toggleMute()

        await controller.end()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(call.hungUp)
        XCTAssertEqual(try XCTUnwrap(transport.requests.last).httpMethod, "DELETE")
    }

    // MARK: Push to talk

    func testAFingerOnTheOrbOpensTheMicrophoneAndClosesItWhenItLeaves() async {
        settings.microphone = .hold
        await startLiveSession()
        transport.responses = [response(204), response(204)]

        await controller.hold(true)
        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
        XCTAssertTrue(controller.isHeld)

        await controller.hold(false)
        // The orb reports the end of a short press as a tap too.
        await controller.tap()
        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
        XCTAssertFalse(controller.isHeld)
        XCTAssertEqual(transport.requests.suffix(2).map { transport.jsonBody(of: $0) }, [["type": "unmute"], ["type": "mute"]])
    }

    func testATapStillStartsTheCallWithTheMicrophoneClosed() async {
        settings.microphone = .hold
        transport.responses = [opened, response(204)]

        await controller.hold(true)
        await controller.hold(false)
        await controller.tap()
        await call.emit(.sessionStarted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
    }

    func testWhatCannotHoldOpensTheMicrophoneWithAPressAndClosesItWithAnother() async {
        settings.microphone = .hold
        await startLiveSession()

        await call.emit(.headsetMuteChanged(muted: false))
        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(controller.isHeld)
        // The Live Activity.
        await controller.toggleMute()
        XCTAssertEqual(controller.state, .live(muted: true))
    }

    func testAFingerThatLeftWhileTheCallWasLostDoesNotFindTheMicrophoneOpenAgain() async {
        settings.microphone = .hold
        await startLiveSession()
        await controller.hold(true)
        transport.responses = [openedAgain, response(204)]
        duringWait[1] = { [unowned self] in
            await controller.hold(false)
            await call.emit(.sessionStarted)
        }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
    }

    func testInTheOtherModesAFingerOnTheOrbOnlyTaps() async {
        for mode in [MicrophoneMode.tap, .open] {
            settings.microphone = mode
            controller = makeController()
            transport.responses = [opened, response(204), response(204)]
            await controller.start()
            await calls.last!.emit(.sessionStarted)
            let before = controller.state

            await controller.hold(true)
            await controller.hold(false)

            XCTAssertEqual(controller.state, before)
            await controller.tap()
            XCTAssertNotEqual(controller.state, before)
        }
    }

    // MARK: Microphone open from the start

    func testTheMicrophoneOpensWithTheCallAndTheCompanionKnows() async {
        settings.microphone = .open
        transport.responses = [opened, response(204), response(204)]
        await controller.start()
        await call.emit(.sessionStarted)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
        // The companion counts every new session as muted.
        XCTAssertEqual(transport.requests.compactMap { transport.jsonBody(of: $0)?["type"] }, ["connected", "unmute"])
        XCTAssertEqual(feedback.sounds, [.start])
    }

    func testAMicrophoneTheUserClosedStaysClosedAfterALoss() async {
        settings.microphone = .open
        await startLiveSession()
        await controller.tap()
        XCTAssertEqual(controller.state, .live(muted: true))
        transport.responses = [openedAgain, response(204)]
        duringWait[1] = { [unowned self] in await call.emit(.sessionStarted) }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
    }

    func testRemovingTheAirPodsClosesAMicrophoneThatIsAlwaysOpen() async {
        settings.microphone = .open
        await startLiveSession()

        await call.emit(.headsetLost)

        XCTAssertEqual(controller.state, .live(muted: true))
    }

    func testANewModeAppliesToTheRunningCall() async {
        await startLiveSession()

        await controller.setMicrophone(.open)
        XCTAssertEqual(controller.state, .live(muted: false))
        await controller.setMicrophone(.tap)
        XCTAssertEqual(controller.state, .live(muted: false))
        await controller.setMicrophone(.hold)
        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
    }

    // MARK: The other settings

    func testTheChoicesAreThereAtTheNextLaunch() {
        let defaults = UserDefaults(suiteName: "T3VoiceTests")!
        XCTAssertEqual(settings.microphone, .tap)
        XCTAssertTrue(settings.asksFaceID)
        let model = ModelChoice(instanceId: "codex", model: "gpt-6.1-terra", effort: "high")
        settings.microphone = .hold
        settings.asksFaceID = false
        settings.newThreadModel = model

        let next = AppSettings(defaults: defaults)

        XCTAssertEqual(next.microphone, .hold)
        XCTAssertFalse(next.asksFaceID)
        XCTAssertEqual(next.newThreadModel, model)
        next.newThreadModel = nil
        XCTAssertNil(AppSettings(defaults: defaults).newThreadModel)
    }

    func testTheCompanionGetsTheChoicesBeforeTheFirstWordsAndEachChange() async throws {
        settings.announcesFinished = false
        transport.responses = [opened, response(204), response(204), response(204)]
        await controller.start()
        await call.emit(.sessionStarted)

        XCTAssertEqual(transport.requests.map { $0.url?.lastPathComponent }, ["sessions", "preferences", "events"])
        XCTAssertEqual(transport.requests[1].httpMethod, "PUT")
        XCTAssertEqual(try body(of: transport.requests[1]), ["announceFinished": false])

        settings.newThreadModel = ModelChoice(instanceId: "codex", model: "big", effort: nil)
        await controller.sendPreferences()

        XCTAssertEqual(
            try body(of: XCTUnwrap(transport.requests.last)),
            ["announceFinished": false, "newThreadModel": ["instanceId": "codex", "model": "big", "effort": NSNull()] as NSDictionary]
        )
    }

    func testWithoutTheWaitingSoundTheAssistantActsInSilence() async {
        await startLiveSession()
        await askForAnAction()
        XCTAssertTrue(feedback.actingSoundPlays)

        controller.setPlaysWaitingSound(false)
        XCTAssertFalse(feedback.actingSoundPlays)
        await call.emit(.assistantSpeaks)
        XCTAssertFalse(feedback.actingSoundPlays)
        XCTAssertTrue(controller.acting)
    }

    func testACallStartsOnTheSpeakerOnlyWithoutAHeadset() async {
        settings.startsOnSpeaker = true
        await startLiveSession()
        XCTAssertTrue(controller.speaker)
        XCTAssertTrue(call.speakerOn)
        await controller.end()

        transport.responses = [opened, response(204)]
        await controller.start()
        calls[1].hasHeadset = true
        await calls[1].emit(.sessionStarted)
        XCTAssertFalse(controller.speaker)
        XCTAssertFalse(calls[1].speakerOn)
    }

    // MARK: The sound while the assistant acts

    func testTheActingSoundPlaysUntilTheAssistantTellsTheResult() async {
        await startLiveSession()
        await askForAnAction()
        XCTAssertTrue(feedback.actingSoundPlays)

        // "Je m'en occupe" comes before the result, which the same turn then tells.
        await call.emit(.assistantSpeaks)
        XCTAssertTrue(feedback.actingSoundPlays)
        await call.emit(.assistantLearns)
        XCTAssertTrue(feedback.actingSoundPlays)
        await call.emit(.assistantSpeaks)
        XCTAssertFalse(feedback.actingSoundPlays)
        await call.emit(.assistantSpeaks)
        XCTAssertFalse(feedback.actingSoundPlays)
    }

    func testNewsDuringALongTaskPlaysNoActingSound() async {
        await startLiveSession()

        await call.emit(.assistantLearns)
        await call.emit(.assistantSpeaks)

        XCTAssertFalse(feedback.actingSoundPlays)
    }

    func testAPressToTalkStopsTheActingSoundForGood() async {
        await startLiveSession()
        await askForAnAction()
        await controller.toggleMute()
        XCTAssertTrue(feedback.actingSoundPlays)

        await controller.toggleMute()
        XCTAssertFalse(feedback.actingSoundPlays)
        await call.emit(.assistantSpeaks)
        XCTAssertFalse(feedback.actingSoundPlays)
    }

    func testEndingTheSessionStopsTheActingSound() async {
        await startLiveSession()
        await askForAnAction()

        await controller.end()

        XCTAssertFalse(feedback.actingSoundPlays)
    }

    // MARK: Typing to the assistant

    func testTypingDuringACallSendsTheTextAndShowsItInTheCaptions() async throws {
        await startLiveSession()
        transport.responses = [response(204)]

        let sent = await controller.say("Où en est le menu ?")

        XCTAssertTrue(sent)
        let request = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions/s1/text"))
        XCTAssertEqual(transport.jsonBody(of: request), ["text": "Où en est le menu ?"])
        XCTAssertEqual(controller.captions.turns.map(\.text), ["Où en est le menu ?"])
        // The voice engine says nothing while the assistant looks for its answer.
        XCTAssertTrue(controller.answerDue)
        XCTAssertFalse(feedback.actingSoundPlays)
        await call.emit(.assistantSpeaks)
        XCTAssertFalse(controller.answerDue)
    }

    func testTypingWithoutACallStartsOneAndSendsTheTextOnceItIsLive() async {
        transport.responses = [opened, response(204), response(204)]

        let accepted = await controller.say("Où en est le menu ?")

        XCTAssertTrue(accepted)
        XCTAssertEqual(authenticator.askCount, 1)
        XCTAssertEqual(transport.requests.count, 1)

        await call.emit(.sessionStarted)

        // The text comes after "connected", which starts the assistant's first words.
        XCTAssertEqual(transport.requests.compactMap { transport.jsonBody(of: $0)?["type"] }, ["connected"])
        XCTAssertEqual(transport.jsonBody(of: transport.requests.last!), ["text": "Où en est le menu ?"])
        XCTAssertNil(controller.takeWaitingText())
    }

    func testATextThatStartsNoCallGoesBackToTheField() async {
        authenticator.allows = false

        let accepted = await controller.say("Où en est le menu ?")

        XCTAssertFalse(accepted)
        XCTAssertNil(controller.takeWaitingText())
    }

    func testATextWhoseCallEndsBeforeItIsLiveIsNotLost() async {
        transport.responses = [opened, response(204)]
        _ = await controller.say("Où en est le menu ?")

        await call.emit(.lost)

        XCTAssertEqual(controller.takeWaitingText(), "Où en est le menu ?")
        XCTAssertNil(controller.takeWaitingText())
    }

    func testTheCaptionsGoAwayWithTheCall() async {
        await startLiveSession()
        await call.emit(.transcript(.started(turn: "a", .assistant, "Salut")))
        XCTAssertEqual(controller.captions.turns.count, 1)

        await controller.end()

        XCTAssertTrue(controller.captions.turns.isEmpty)
    }

    // MARK: Ending

    func testTheEndButtonClosesTheMicrophoneAndTheSessionOnTheCompanion() async throws {
        await startLiveSession()

        await controller.end()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(call.hungUp)
        let delete = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(delete.httpMethod, "DELETE")
        XCTAssertEqual(delete.url, URL(string: "https://voice.example.com/sessions/s1"))
        XCTAssertEqual(delete.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        XCTAssertEqual(feedback.shown.suffix(2), [.ending(.user), .idle])
    }

    func testSayingFinEndsTheSessionWithoutASound() async {
        // "fin" or "c'est bon, merci": the voice model calls end_session and the companion
        // closes the session itself.
        await startLiveSession()
        transport.responses = [response(200, json: #"{"problem":null}"#)]

        await call.emit(.sessionClosed)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertNil(controller.lastFailure)
        XCTAssertTrue(call.hungUp)
        // The opening, the "connected" event and why it ended, but no DELETE.
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["POST", "POST", "GET"])
        XCTAssertEqual(feedback.shown.suffix(2), [.ending(.voice), .idle])
        XCTAssertEqual(feedback.sounds, [.start])
    }

    func testTheAppSaysThatTheCompanionStoppedWhenItIsAlreadyGone() async {
        await startLiveSession()
        transport.responses = [response(502)]

        await call.emit(.sessionClosed)

        XCTAssertEqual(
            controller.lastFailure,
            .companion(.voiceUnavailable(CallProblem(reason: .stopping, backAt: nil)))
        )
    }

    func testACallLostBeforeItIsLiveEndsTheSessionAndClosesItOnTheCompanion() async {
        transport.responses = [opened, response(204)]
        await controller.start()

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.lastFailure, .lost)
        XCTAssertTrue(call.hungUp)
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["POST", "DELETE"])
    }

    func testEndingWhileTheCompanionOpensTheSessionClosesItWhenItsAnswerArrives() async throws {
        // GPT-Live can take 15 s to answer: the user may give up before.
        let transport = transport!, controller = controller!
        transport.responses = [opened, response(204)]
        transport.whileWaiting = { [unowned transport] in
            transport.whileWaiting = nil
            await controller.end()
        }

        await controller.start()

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(call.hungUp)
        XCTAssertNil(call.acceptedAnswer)
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["POST", "DELETE"])
        XCTAssertEqual(transport.requests.last?.url, URL(string: "https://voice.example.com/sessions/s1"))
        XCTAssertFalse(feedback.shown.contains(.live(muted: true)))
    }

    func testEndWithoutASessionClearsALeftoverLiveActivity() async {
        // The app was killed during a session: its Live Activity still shows the microphone,
        // and its End button starts a new app process with no session.
        await controller.end()

        XCTAssertEqual(feedback.shown, [.idle])
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testForgettingTheCompanionWhileItOpensTheSessionStillClosesIt() async throws {
        // "Oublier" ends the session, then deletes the token before the companion answered.
        let transport = transport!, controller = controller!, store = store!
        transport.responses = [opened, response(204)]
        transport.whileWaiting = { [unowned transport] in
            transport.whileWaiting = nil
            await controller.end()
            store.connection = nil
        }

        await controller.start()

        let delete = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(delete.httpMethod, "DELETE")
        XCTAssertEqual(delete.url, URL(string: "https://voice.example.com/sessions/s1"))
        XCTAssertEqual(delete.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
    }

    func testEventsFromAnEndedCallAreIgnored() async {
        await startLiveSession()
        await controller.end()
        let oldCall = call
        transport.responses = [opened]
        await controller.start()

        await oldCall.emit(.sessionClosed)

        XCTAssertEqual(controller.state, .connecting)
        XCTAssertFalse(calls[1].hungUp)
    }

    // MARK: A lost connection

    private let openedAgain = response(201, json: #"{"sessionId":"s2","sdp":"v=0 answer 2"}"#)

    func testALostCallComesBackWithoutFaceIDAndWithTheMicrophoneClosed() async throws {
        await startLiveSession()
        transport.responses = [openedAgain, response(204)]
        duringWait[1] = { [unowned self] in
            XCTAssertEqual(controller.state, .reconnecting)
            XCTAssertTrue(call.muted)
            now += 1
            await call.emit(.sessionStarted)
        }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(authenticator.askCount, 1)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(call.acceptedAnswer, "v=0 answer 2")
        XCTAssertEqual(feedback.sounds, [.start, .lost, .start])
        let sent = transport.requests.suffix(2)
        XCTAssertEqual(
            try body(of: XCTUnwrap(sent.first)),
            ["sdp": "v=0 offer 1", "timeZone": "Europe/Paris", "resumes": true]
        )
        let event = try XCTUnwrap(sent.last)
        XCTAssertEqual(event.url, URL(string: "https://voice.example.com/sessions/s2/events"))
        XCTAssertEqual(try body(of: event), ["type": "reconnected", "lostSeconds": 16])
    }

    func testAConnectionThatComesBackKeepsTheSessionAndTheMicrophoneAsItWas() async throws {
        await startLiveSession()
        transport.responses = [response(204), response(204), response(204)]
        await controller.toggleMute()

        await call.emit(.dropped)
        XCTAssertEqual(controller.state, .reconnecting)
        XCTAssertTrue(call.muted)
        now += 9
        await call.emit(.recovered)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
        XCTAssertEqual(call.reconnections, 0)
        XCTAssertEqual(feedback.sounds, [.start, .microphoneOpen, .lost, .start])
        let event = try XCTUnwrap(transport.requests.dropLast().last)
        XCTAssertEqual(event.url, URL(string: "https://voice.example.com/sessions/s1/events"))
        XCTAssertEqual(try body(of: event), ["type": "recovered", "lostSeconds": 15])
    }

    func testAConnectionThatDoesNotComeBackIsMadeAgainWithASingleSound() async throws {
        await startLiveSession()
        transport.responses = [openedAgain, response(204)]
        duringWait[1] = { [unowned self] in
            // Too late: a new session is on its way.
            await call.emit(.recovered)
            XCTAssertEqual(controller.state, .reconnecting)
            await call.emit(.sessionStarted)
        }

        await call.emit(.dropped)
        now += 13
        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(call.reconnections, 1)
        XCTAssertEqual(feedback.sounds, [.start, .lost, .start])
        XCTAssertEqual(try body(of: XCTUnwrap(transport.requests.last)), ["type": "reconnected", "lostSeconds": 28])
    }

    func testAMicrophoneOpenBeforeTheLossIsOpenAgainAfterIt() async {
        await startLiveSession()
        transport.responses = [response(204), openedAgain, response(204), response(204)]
        await controller.toggleMute()
        duringWait[1] = { [unowned self] in
            XCTAssertTrue(call.muted)
            await call.emit(.sessionStarted)
        }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
        // The companion counts every new session as muted.
        XCTAssertEqual(transport.jsonBody(of: transport.requests.last!), ["type": "unmute"])
    }

    func testALostCallTriesAgainUntilTheNetworkIsBack() async {
        await startLiveSession()
        // No answer to the first two tries.
        duringWait[2] = { [unowned self] in transport.responses = [openedAgain, response(204)] }
        duringWait[3] = { [unowned self] in await call.emit(.sessionStarted) }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(call.reconnections, 3)
        XCTAssertFalse(call.hungUp)
    }

    func testALostCallGivesUpAfterFiveMinutesWithASound() async {
        await startLiveSession()

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.lastFailure, .network(.cannotConnectToHost))
        XCTAssertTrue(call.hungUp)
        XCTAssertEqual(call.reconnections, 150)
        XCTAssertEqual(feedback.sounds, [.start, .lost, .gaveUp])
        XCTAssertEqual(transport.requests.last?.httpMethod, "DELETE")
    }

    func testEndingWhileTheCallComesBackStopsTheTriesAndClosesTheNewSession() async {
        let transport = transport!, controller = controller!
        await startLiveSession()
        // The end closes the first session while the second one opens.
        transport.responses = [response(204), openedAgain, response(204)]
        transport.whileWaiting = { [unowned transport] in
            transport.whileWaiting = nil
            await controller.end()
        }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(call.hungUp)
        XCTAssertEqual(call.reconnections, 1)
        XCTAssertNil(controller.lastFailure)
        XCTAssertEqual(
            transport.requests.suffix(2).map(\.url),
            ["s1", "s2"].map { URL(string: "https://voice.example.com/sessions/\($0)") }
        )
        XCTAssertEqual(feedback.sounds, [.start, .lost])
    }

    func testACallLostTwiceKeepsASingleSeriesOfTries() async {
        await startLiveSession()
        transport.responses = [openedAgain, response(204), openedAgain, response(204)]
        duringWait[1] = { [unowned self] in
            await call.emit(.sessionStarted)
            now += 5
            await call.emit(.lost)
        }
        duringWait[2] = { [unowned self] in await call.emit(.sessionStarted) }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(call.reconnections, 2)
        XCTAssertEqual(feedback.sounds, [.start, .lost, .start, .lost, .start])
    }

    // MARK: A phone call during the call

    func testADeclinedPhoneCallKeepsTheConversationAndTheMicrophoneAsItWas() async throws {
        await startLiveSession()
        transport.responses = [response(204), response(204), response(204)]
        await controller.toggleMute()
        duringWait[1] = { [unowned self] in
            XCTAssertEqual(controller.state, .paused(until: now + 300))
            XCTAssertTrue(call.muted)
            XCTAssertTrue(call.silenced)
            now += 8
            await call.emit(.canResume)
        }

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .live(muted: false))
        XCTAssertFalse(call.muted)
        XCTAssertFalse(call.isDisconnected)
        XCTAssertEqual(call.reconnections, 0)
        XCTAssertEqual(feedback.sounds, [.start, .microphoneOpen, .start])
        XCTAssertNil(feedback.activityEnd)
        XCTAssertEqual(
            try transport.requests.suffix(2).map { try body(of: $0) },
            [["type": "paused"], ["type": "resumed"]]
        )
    }

    func testAfterAnAnsweredPhoneCallANewSessionGoesOnWithTheMicrophoneClosed() async throws {
        await startLiveSession()
        controller.toggleSpeaker()
        transport.responses = [response(204), response(204), openedAgain, response(204)]
        await controller.toggleMute()
        duringWait[2] = { [unowned self] in
            XCTAssertTrue(call.isDisconnected)
            now += 3 * 60
            await call.emit(.canResume)
        }
        duringWait[3] = { [unowned self] in await call.emit(.sessionStarted) }

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertFalse(controller.speaker)
        XCTAssertEqual(authenticator.askCount, 1)
        XCTAssertEqual(feedback.sounds, [.start, .microphoneOpen, .start])
        let event = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(event.url, URL(string: "https://voice.example.com/sessions/s2/events"))
        XCTAssertEqual(try body(of: event), ["type": "reconnected", "lostSeconds": 215])
    }

    func testAPauseOfFiveMinutesEndsTheCallWithoutASound() async {
        await startLiveSession()

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(call.hungUp)
        XCTAssertNil(controller.lastFailure)
        XCTAssertEqual(feedback.sounds, [.start])
        XCTAssertEqual(feedback.activityEnd, Date(timeIntervalSince1970: 300))
    }

    func testAnAppSuspendedForMoreThanFiveMinutesOpensWithoutTheCallAndTheNextOneAsksForFaceID() async {
        await startLiveSession()
        duringWait[2] = { [unowned self] in
            now += 6 * 60
            await call.emit(.canResume)
            XCTAssertEqual(controller.state, .idle)
            XCTAssertEqual(call.reconnections, 0)
        }
        await call.emit(.interrupted)

        await controller.start()

        XCTAssertEqual(authenticator.askCount, 2)
        XCTAssertEqual(calls.count, 2)
    }

    func testTheIconAfterALongPauseStartsANewCall() async {
        await startLiveSession()
        duringWait[2] = { [unowned self] in
            now += 6 * 60
            transport.responses = [openedAgain]
            // iOS can wake the app with this before anything else.
            await controller.start()
        }

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .connecting)
        XCTAssertEqual(authenticator.askCount, 2)
        XCTAssertEqual(calls.count, 2)
    }

    func testOpeningTheAppDuringThePhoneCallKeepsThePauseAndATapEndsItLater() async {
        await startLiveSession()
        transport.responses = [response(204), openedAgain, response(204)]
        duringWait[2] = { [unowned self] in
            call.isOnThePhone = true
            await call.emit(.canResume)
            XCTAssertEqual(call.reconnections, 0)
            call.isOnThePhone = false
            await controller.tap()
        }
        duringWait[3] = { [unowned self] in await call.emit(.sessionStarted) }

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(calls.count, 1)
    }

    func testAConnectionLostDuringAShortPauseIsMadeAgain() async {
        await startLiveSession()
        transport.responses = [response(204), openedAgain, response(204)]
        duringWait[1] = { [unowned self] in
            await call.emit(.lost)
            await call.emit(.canResume)
        }
        duringWait[2] = { [unowned self] in await call.emit(.sessionStarted) }

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(call.reconnections, 1)
        XCTAssertEqual(feedback.sounds, [.start, .start])
    }

    func testAPhoneCallDuringADropStopsTheTries() async {
        await startLiveSession()
        duringWait[3] = { [unowned self] in await call.emit(.interrupted) }
        duringWait[4] = { [unowned self] in
            // The drop counts in the five minutes.
            XCTAssertEqual(controller.state, .paused(until: Date(timeIntervalSince1970: 300)))
            XCTAssertTrue(call.isDisconnected)
            await controller.end()
        }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(call.reconnections, 3)
        XCTAssertEqual(feedback.sounds, [.start, .lost])
    }

    func testACallThatAPhoneCallKeptFromStartingSaysItsFirstWordsAfterIt() async {
        transport.responses = [opened, response(204), openedAgain, response(204)]
        duringWait[1] = { [unowned self] in await call.emit(.canResume) }
        duringWait[2] = { [unowned self] in await call.emit(.sessionStarted) }
        await controller.start()

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(transport.jsonBody(of: transport.requests.last!), ["type": "connected"])
    }

    func testATextTypedDuringAShortPauseLeavesAfterIt() async {
        await startLiveSession()
        transport.responses = [response(204), response(204), response(204)]
        duringWait[1] = { [unowned self] in _ = await controller.say("Et les tests ?") }

        await call.emit(.interrupted)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(transport.jsonBody(of: transport.requests.last!), ["text": "Et les tests ?"])
    }

    // MARK: Speaker

    func testTheSpeakerButtonSendsTheVoiceToTheSpeakerAndBack() async {
        await startLiveSession()

        controller.toggleSpeaker()

        XCTAssertTrue(controller.speaker)
        XCTAssertTrue(call.speakerOn)
        XCTAssertEqual(feedback.speakerShown, [true])

        controller.toggleSpeaker()

        XCTAssertFalse(controller.speaker)
        XCTAssertFalse(call.speakerOn)
        XCTAssertEqual(feedback.speakerShown, [true, false])
        // Only the output changes: the call and the session go on.
        XCTAssertFalse(call.hungUp)
    }

    func testEachNewSessionStartsWithTheSpeakerOff() async {
        await startLiveSession()
        controller.toggleSpeaker()
        await controller.end()

        transport.responses = [opened]
        await controller.start()
        await calls[1].emit(.sessionStarted)

        XCTAssertFalse(controller.speaker)
        XCTAssertFalse(calls[1].speakerOn)
        XCTAssertEqual(feedback.speakerShown.last, false)
    }

    func testTheSpeakerButtonDoesNothingBeforeTheSessionIsLive() async {
        transport.responses = [opened]
        await controller.start()

        controller.toggleSpeaker()

        XCTAssertFalse(controller.speaker)
        XCTAssertFalse(call.speakerOn)
        XCTAssertEqual(feedback.speakerShown, [])
    }

    func testASpeakerTheCallCannotSetStaysOff() async {
        await startLiveSession()
        call.speakerError = VoiceCallError.failed

        controller.toggleSpeaker()

        XCTAssertFalse(controller.speaker)
        XCTAssertEqual(feedback.speakerShown, [])
    }

    func testWhenIOSMovesTheVoiceOffTheSpeakerTheButtonShowsItOff() async {
        // Plugging in the AirPods while the speaker is on: iOS sends the voice to them.
        await startLiveSession()
        controller.toggleSpeaker()

        await call.leaveSpeaker()

        XCTAssertFalse(controller.speaker)
        XCTAssertEqual(feedback.speakerShown, [true, false])
        XCTAssertFalse(call.hungUp)
    }

    func testARouteChangeNeverTurnsTheSpeakerOn() async {
        // Taking out the AirPods with the speaker off: the voice goes to the earpiece, not
        // to the speaker, so an answer about the code never plays aloud by surprise.
        await startLiveSession()

        await call.emit(.routeChanged)

        XCTAssertFalse(controller.speaker)
        XCTAssertFalse(call.speakerOn)
        XCTAssertEqual(feedback.speakerShown, [])
    }

    func testTheSpeakerButtonWithoutASessionClearsALeftoverLiveActivity() async {
        // The app was killed during a session: its Speaker button starts a new app process
        // with no session, like the End button.
        controller.toggleSpeaker()

        XCTAssertEqual(feedback.shown, [.idle])
        XCTAssertEqual(feedback.speakerShown, [])
    }

    func testARouteChangeReportedBeforeATapDoesNotTurnTheSpeakerButtonOff() async {
        // The route change of AirPods connecting arrives after the user turned the speaker on:
        // the voice is on the speaker, so the button must say so.
        await startLiveSession()
        controller.toggleSpeaker()

        await call.emit(.routeChanged)

        XCTAssertTrue(controller.speaker)
        XCTAssertEqual(feedback.speakerShown, [true])
    }

    // MARK: Helpers

    private func makeController(callStartError: Error? = nil, acceptError: Error? = nil) -> VoiceSessionController {
        VoiceSessionController(
            client: CompanionClient(transport: transport, store: store),
            authenticator: authenticator,
            settings: settings,
            makeCall: { [unowned self] in
                let call = FakeVoiceCall()
                call.startError = callStartError
                call.acceptError = acceptError
                calls.append(call)
                return call
            },
            feedback: feedback,
            timeZone: "Europe/Paris",
            now: { [unowned self] in now },
            sleep: { [unowned self] seconds in
                waits += 1
                await duringWait[waits]?()
                now += seconds
            }
        )
    }

    private func body(of request: URLRequest) throws -> NSDictionary? {
        try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary
    }

    private func askForAnAction() async {
        await controller.toggleMute()
        await call.emit(.userSpeaks)
        await call.emit(.assistantActs)
    }
}
