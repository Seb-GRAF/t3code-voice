// Faults found by trying to break the calls.

import XCTest
@testable import T3Voice

@MainActor
final class BreakageTests: XCTestCase {
    private let opened = response(201, json: #"{"sessionId":"s1","sdp":"v=0 answer"}"#)
    private let noQuota = response(503, json: #"{"error":"voice_unavailable","reason":"quota","backAt":null}"#)

    private var transport: FakeTransport!
    private var settings: AppSettings!
    private var call: FakeVoiceCall!
    private var feedback: FakeFeedback!
    private var controller: VoiceSessionController!
    private var now = Date(timeIntervalSince1970: 0)
    private var duringWait: () async -> Void = {}

    override func setUp() async throws {
        transport = FakeTransport()
        settings = newSettings()
        call = FakeVoiceCall()
        feedback = FakeFeedback()
        let paired = CompanionConnection(companionURL: URL(string: "https://voice.example.com")!, token: "device-token-1")
        controller = VoiceSessionController(
            client: CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)),
            authenticator: FakeAuthenticator(),
            settings: settings,
            makeCall: { [unowned self] in call },
            feedback: feedback,
            timeZone: "Europe/Paris",
            now: { [unowned self] in now },
            sleep: { [unowned self] seconds in
                now += seconds
                await duringWait()
            }
        )
    }

    private func startLiveSession() async {
        transport.responses = [opened, response(204), response(204)]
        await controller.start()
        await call.emit(.sessionStarted)
    }

    func testACallThatDoesNotStartIsHeard() async {
        // Started by Siri or the Action button, with the iPhone in a pocket.
        transport.responses = [noQuota]

        await controller.start()

        XCTAssertEqual(feedback.sounds, [.gaveUp])
    }

    func testACallTheCompanionClosesIsHeard() async {
        await startLiveSession()
        transport.responses = [response(200, json: #"{"problem":{"reason":"quota","backAt":null}}"#)]

        await call.emit(.sessionClosed)

        XCTAssertEqual(feedback.sounds, [.start, .gaveUp])
        XCTAssertEqual(controller.lastFailure, .companion(.voiceUnavailable(CallProblem(reason: .quota, backAt: nil))))
    }

    func testACallComesBackAfterATunnelOfTwoMinutes() async {
        await startLiveSession()
        let tunnelEnds = now + 120
        duringWait = { [unowned self] in
            guard now >= tunnelEnds, controller.state == .reconnecting else { return }
            if transport.responses.isEmpty {
                transport.responses = [opened, response(204), response(204)]
            } else {
                await call.emit(.sessionStarted)
            }
        }
        transport.responses = []

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(feedback.sounds, [.start, .lost, .start])
    }

    func testACallLostWithTheQuotaDoesNotBlameTheConnection() async {
        await startLiveSession()
        transport.responses = [noQuota]

        await call.emit(.lost)

        XCTAssertEqual(controller.lastFailure, .companion(.voiceUnavailable(CallProblem(reason: .quota, backAt: nil))))
        XCTAssertEqual(call.reconnections, 1)
    }

    func testTheMicrophoneStaysClosedWhenTheAirPodsLeaveDuringADrop() async {
        settings.microphone = .open
        await startLiveSession()
        transport.responses = [opened, response(204)]
        duringWait = { [unowned self] in
            await call.emit(.headsetLost)
            await call.emit(.sessionStarted)
        }

        await call.emit(.lost)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertTrue(call.muted)
    }

    func testAirPodsBackInTellThatTheMicrophoneStayedClosed() async {
        settings.microphone = .open
        await startLiveSession()
        XCTAssertEqual(controller.state, .live(muted: false))
        await call.emit(.headsetLost)
        let sounds = feedback.sounds

        call.hasHeadset = true
        await call.emit(.routeChanged)

        XCTAssertEqual(controller.state, .live(muted: true))
        XCTAssertEqual(feedback.sounds, sounds + [.microphoneClosed])
    }
}
