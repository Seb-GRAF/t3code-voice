// The app's calls to the companion, through a fake network and a fake Keychain: what is sent,
// what is stored, and what each answer of the companion gives.

import XCTest
@testable import T3Voice

final class CompanionClientTests: XCTestCase {
    private let qrCode = PairingQRCode("t3voice://pair?url=https%3A%2F%2Fvoice.example.com&code=one-time-code")!
    private let paired = CompanionConnection(
        companionURL: URL(string: "https://voice.example.com")!,
        token: "device-token-1"
    )
    private var session: OpenedSession { OpenedSession(id: "s1", answer: "v=0 answer", connection: paired) }

    // MARK: Pairing

    func testPairingSendsTheCodeAndStoresTheConnection() async throws {
        let transport = FakeTransport()
        transport.responses = [response(200, json: #"{"token":"device-token-1","device":{"id":"d1","name":"iPhone"}}"#)]
        let store = InMemoryConnectionStore()
        let client = CompanionClient(transport: transport, store: store)

        let result = try await client.pair(with: qrCode, deviceName: "iPhone de Thomas")

        XCTAssertEqual(result, .paired(paired))
        XCTAssertEqual(store.connection, paired)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/pair"))
        XCTAssertEqual(transport.jsonBody(of: request), ["code": "one-time-code", "name": "iPhone de Thomas"])
    }

    func testAWrongUsedOrExpiredCodeIsRefusedAndNothingIsStored() async throws {
        let transport = FakeTransport()
        transport.responses = [response(401)]
        let store = InMemoryConnectionStore()

        let result = try await CompanionClient(transport: transport, store: store)
            .pair(with: qrCode, deviceName: "iPhone")

        XCTAssertEqual(result, .refused)
        XCTAssertNil(store.connection)
    }

    func testTooManyWrongCodesSaysWhenToRetry() async throws {
        let transport = FakeTransport()
        transport.responses = [response(429, headers: ["retry-after": "420"])]

        let result = try await CompanionClient(transport: transport, store: InMemoryConnectionStore())
            .pair(with: qrCode, deviceName: "iPhone")

        XCTAssertEqual(result, .limited(retryAfterSeconds: 420))
    }

    // MARK: Threads

    func testTheThreadsAreAskedWithTheDeviceTokenAndRead() async throws {
        let transport = FakeTransport()
        transport.responses = [response(200, json: """
        {"threads":[{"id":"t1","title":"Fix the Reviews tests","project":{"id":"p1","title":"Joombo"},"state":"waiting_for_input",
          "updatedAt":"2026-10-26T10:00:00.250Z","model":{"instanceId":"codex","model":"gpt-5.5","effort":null},
          "branch":null,"decisions":["On garde l'ancien menu ?"],"error":null,"readOnly":false,"newerField":1,
          "agents":[{"id":"t2","parentId":"t1","title":"Read the tests","state":"running",
            "model":{"instanceId":"claude","model":"haiku-5.5","effort":null},"startedAt":"2026-10-26T09:59:00.000Z",
            "readOnly":true}]}],
         "older":"cursor-1"}
        """)]
        let client = CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))

        let page = try await client.threads()

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/threads"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        let thread = try XCTUnwrap(page.threads.first)
        XCTAssertEqual(thread.project?.title, "Joombo")
        XCTAssertEqual(thread.state, .waitingForInput)
        XCTAssertEqual(thread.updatedAt.timeIntervalSince1970, 1_793_008_800.25, accuracy: 0.001)
        XCTAssertEqual(thread.agents.map(\.title), ["Read the tests"])
        XCTAssertEqual(page.older, "cursor-1")
    }

    func testANewTokenFromTheCompanionReplacesTheStoredOne() async throws {
        // The companion replaces a token on use once it is 30 days old.
        let transport = FakeTransport()
        transport.responses = [response(200, json: #"{"threads":[],"older":null}"#, headers: ["t3voice-token": "device-token-2"])]
        let store = InMemoryConnectionStore(paired)

        _ = try await CompanionClient(transport: transport, store: store).threads()

        XCTAssertEqual(store.connection?.token, "device-token-2")
        XCTAssertEqual(store.connection?.replacedToken, "device-token-1")
        XCTAssertEqual(store.connection?.companionURL, paired.companionURL)
    }

    func testANewTokenIsNotStoredIfTheConnectionWasForgottenMeanwhile() async throws {
        let transport = FakeTransport()
        let store = InMemoryConnectionStore(paired)
        transport.responses = [response(200, json: #"{"threads":[],"older":null}"#, headers: ["t3voice-token": "device-token-2"])]
        transport.whileWaiting = { store.connection = nil }

        _ = try await CompanionClient(transport: transport, store: store).threads()

        XCTAssertNil(store.connection)
    }

    func testARequestThatLeftWithTheOldTokenGoesAgainWithTheNewOne() async throws {
        // The app and the share sheet send at the same time: the companion refuses the old token once
        // the new one was used.
        let transport = FakeTransport()
        let store = InMemoryConnectionStore(paired)
        transport.responses = [response(401), response(200, json: #"{"threads":[],"older":null}"#)]
        let rotated = CompanionConnection(companionURL: paired.companionURL, token: "device-token-2", replacedToken: "device-token-1")
        transport.whileWaiting = { store.connection = rotated }

        _ = try await CompanionClient(transport: transport, store: store).threads()

        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-2")
        XCTAssertEqual(store.connection, rotated)
    }

    func testTheOldTokenComesBackWhenTheCompanionDroppedTheNewOne() async throws {
        // Nobody had used the new one when another request with the old one got a newer one.
        let transport = FakeTransport()
        let store = InMemoryConnectionStore(
            CompanionConnection(companionURL: paired.companionURL, token: "device-token-2", replacedToken: "device-token-1")
        )
        transport.responses = [response(401), response(200, json: #"{"threads":[],"older":null}"#)]

        _ = try await CompanionClient(transport: transport, store: store).threads()

        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        XCTAssertEqual(store.connection, paired)
    }

    func testARevokedDeviceIsToldItIsNoLongerPaired() async {
        let transport = FakeTransport()
        transport.responses = [response(401)]

        await assertThrows(CompanionError.unauthorized) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).threads()
        }
    }

    func testWhileTheCompanionReconnectsToT3TheThreadsAreUnavailable() async {
        let transport = FakeTransport()
        transport.responses = [response(503, json: #"{"error":"t3_unavailable"}"#)]

        await assertThrows(CompanionError.t3Unavailable) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).threads()
        }
    }

    func testWithoutAConnectionNothingIsSent() async {
        let transport = FakeTransport()

        await assertThrows(CompanionError.notPaired) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore()).threads()
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testASearchWithSpecialCharactersReachesTheCompanionAsTyped() async throws {
        let transport = FakeTransport()
        transport.responses = [response(200, json: #"{"threads":[],"older":null}"#)]

        _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
            .threads(search: "c++ & été", before: "a+b")

        XCTAssertEqual(
            transport.requests.first?.url?.absoluteString,
            "https://voice.example.com/threads?q=c%2B%2B%20%26%20%C3%A9t%C3%A9&before=a%2Bb"
        )
    }

    func testAMessageAlwaysSaysItsModelEvenWhenItKeepsTheThreadsOwn() async throws {
        let transport = FakeTransport()
        transport.responses = [response(202), response(202)]
        let client = CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
        let opus = ModelChoice(instanceId: "claudeAgent", model: "claude-opus-5-6", effort: nil)

        try await client.send(
            NewMessage(id: "m9", text: "Continue", attachments: [], mode: .steer, model: nil, decisions: []),
            to: "t1"
        )
        try await client.send(
            NewMessage(id: "m10", text: "Oui", attachments: [], mode: .queue, model: opus, decisions: ["On publie ?"]),
            to: "t1"
        )

        XCTAssertEqual(transport.requests[0].url, URL(string: "https://voice.example.com/threads/t1/messages"))
        let bodies = try transport.requests.map { try JSONSerialization.jsonObject(with: $0.httpBody!) as? NSDictionary }
        XCTAssertEqual(bodies[0], [
            "commandId": "m9",
            "text": "Continue",
            "attachments": NSArray(),
            "mode": "steer",
            "model": NSNull(),
        ])
        XCTAssertEqual(bodies[1], [
            "commandId": "m10",
            "text": "Oui",
            "attachments": NSArray(),
            "mode": "queue",
            "model": ["instanceId": "claudeAgent", "model": "claude-opus-5-6", "effort": NSNull()],
            "decisions": ["On publie ?"],
        ])
    }

    func testAnIdOfT3IsOnePartOfTheAddressEvenWithReservedCharacters() async throws {
        let transport = FakeTransport()
        transport.responses = [response(204)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
            .stop("thread:delegated-task:command%3Amcp%3A1")

        XCTAssertEqual(
            transport.requests.first?.url?.absoluteString,
            "https://voice.example.com/threads/thread%3Adelegated-task%3Acommand%253Amcp%253A1/stop"
        )
    }

    func testAPictureOfTheMacIsAskedToTheCompanionAndOneOfTheWebGetsNoToken() throws {
        let client = CompanionClient(transport: FakeTransport(), store: InMemoryConnectionStore(paired))

        let file = try XCTUnwrap(client.request(for: PictureSource("/tmp/Écran 1+2.png", in: "t1")))
        let web = try XCTUnwrap(client.request(for: PictureSource("https://example.com/a.png", in: "t1")))

        XCTAssertEqual(
            file.url?.absoluteString,
            "https://voice.example.com/threads/t1/image?path=/tmp/%C3%89cran%201%2B2.png"
        )
        XCTAssertEqual(file.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        XCTAssertEqual(web.url, URL(string: "https://example.com/a.png"))
        XCTAssertNil(web.value(forHTTPHeaderField: "Authorization"))
    }

    // MARK: Voice sessions

    func testOpeningASessionSendsTheOfferAndTheTimeZoneAndReadsTheAnswer() async throws {
        let transport = FakeTransport()
        transport.responses = [response(201, json: #"{"sessionId":"s1","sdp":"v=0 answer"}"#)]
        let client = CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))

        let session = try await client.openSession(offer: "v=0 offer", timeZone: "Europe/Paris")

        XCTAssertEqual(session, OpenedSession(id: "s1", answer: "v=0 answer", connection: paired))
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(transport.jsonBody(of: request), ["sdp": "v=0 offer", "timeZone": "Europe/Paris"])
    }

    func testOpeningASessionStoresANewTokenFromTheCompanionAndClosesWithIt() async throws {
        // Once the new token is used, the old one stops working.
        let transport = FakeTransport()
        transport.responses = [
            response(201, json: #"{"sessionId":"s1","sdp":"v=0"}"#, headers: ["t3voice-token": "device-token-2"]),
            response(204),
        ]
        let store = InMemoryConnectionStore(paired)
        let client = CompanionClient(transport: transport, store: store)

        let opened = try await client.openSession(offer: "v=0", timeZone: "Europe/Paris")
        try await client.closeSession(opened)

        XCTAssertEqual(store.connection?.token, "device-token-2")
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-2")
    }

    func testClosingASessionAfterAnotherRequestGotANewTokenUsesTheNewToken() async throws {
        // GET /threads received the new token while the session was open with the old one.
        let transport = FakeTransport()
        transport.responses = [response(204)]
        var rotated = paired
        rotated.token = "device-token-2"
        rotated.replacedToken = "device-token-1"

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(rotated)).closeSession(session)

        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-2")
    }

    func testWithoutEnoughQuotaTheAppKnowsWhenItIsBack() async {
        let transport = FakeTransport()
        transport.responses = [
            response(503, json: #"{"error":"voice_unavailable","reason":"quota","backAt":"2026-10-29T15:40:00.000Z"}"#),
        ]

        let backAt = Date(timeIntervalSince1970: 1_793_288_400)
        await assertThrows(CompanionError.voiceUnavailable(CallProblem(reason: .quota, backAt: backAt))) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
                .openSession(offer: "v=0", timeZone: "Europe/Paris")
        }
    }

    func testTheQuotaMessageNamesTheDayWhenItIsNotToday() throws {
        let today = try XCTUnwrap(Calendar.current.date(bySettingHour: 17, minute: 5, second: 0, of: Date()))
        let thursday = try XCTUnwrap(DateComponents(calendar: .current, year: 2026, month: 10, day: 29, hour: 8).date)
        let message = { CallProblem(reason: .quota, backAt: $0).message }

        XCTAssertEqual(message(today), "Plus assez de quota pour parler avant 17:05. D'ici là, écris à tes threads.")
        XCTAssertEqual(message(thursday), "Plus assez de quota pour parler avant jeudi 08:00. D'ici là, écris à tes threads.")
    }

    func testTheMessageTellsTheNetworkFromTheMac() {
        XCTAssertEqual(companionMessage(for: URLError(.notConnectedToInternet)), "Ton iPhone n'a pas de réseau.")
        XCTAssertEqual(
            companionMessage(for: URLError(.cannotFindHost)),
            "Ton iPhone ne trouve pas ton Mac. Ouvre Tailscale et active-le."
        )
        XCTAssertEqual(
            companionMessage(for: URLError(.timedOut)),
            "Ton Mac ne répond pas. Vérifie ton réseau. Si ton Mac dort, il faut l'ouvrir."
        )
    }

    func testWhenOpenAIRefusesTheVoiceEngineFailed() async {
        let transport = FakeTransport()
        transport.responses = [response(502, json: #"{"error":"voice_engine_failed"}"#)]

        await assertThrows(CompanionError.voiceEngineFailed) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
                .openSession(offer: "v=0", timeZone: "Europe/Paris")
        }
    }

    func testABadGatewayFromTheTunnelMeansTheCompanionIsDownNotOpenAI() async {
        let transport = FakeTransport()
        transport.responses = [response(502, json: "<html>Bad gateway</html>")]

        await assertThrows(CompanionError.unreachable) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
                .openSession(offer: "v=0", timeZone: "Europe/Paris")
        }
    }

    func testAServiceUnavailableFromTheTunnelMeansTheCompanionIsDown() async {
        let transport = FakeTransport()
        transport.responses = [response(503, json: "<html>Service unavailable</html>")]

        await assertThrows(CompanionError.unreachable) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
                .openSession(offer: "v=0", timeZone: "Europe/Paris")
        }
    }

    func testActivityThroughATunnelWithNoCompanionBehindIt() async {
        let transport = FakeTransport()
        transport.responses = [response(530, json: "error code: 1033")]

        await assertThrows(CompanionError.unreachable) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).threads()
        }
    }

    func testOverTheDailyBudgetNoSessionOpens() async {
        let transport = FakeTransport()
        transport.responses = [response(403, json: #"{"error":"budget_reached"}"#)]

        await assertThrows(CompanionError.budgetReached) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
                .openSession(offer: "v=0", timeZone: "Europe/Paris")
        }
    }

    func testMutingSendsTheEventOfTheSession() async throws {
        let transport = FakeTransport()
        transport.responses = [response(204)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).send(.mute, in: session)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions/s1/events"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        XCTAssertEqual(transport.jsonBody(of: request), ["type": "mute"])
    }

    func testThePushAddressGoesToThePairedCompanion() async throws {
        let transport = FakeTransport()
        transport.responses = [response(204)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
            .savePushAddress(token: "0a1b", topic: "com.example.t3voice")

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/devices/me/push"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
        XCTAssertEqual(transport.jsonBody(of: request), ["token": "0a1b", "topic": "com.example.t3voice"])
    }

    func testAnEventForASessionTheCompanionNoLongerHasIsNotAnError() async throws {
        let transport = FakeTransport()
        transport.responses = [response(404, json: #"{"error":"not_found"}"#)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).send(.unmute, in: session)
    }

    func testARevokedDeviceCannotOpenASession() async {
        let transport = FakeTransport()
        transport.responses = [response(401)]

        await assertThrows(CompanionError.unauthorized) {
            _ = try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired))
                .openSession(offer: "v=0", timeZone: "Europe/Paris")
        }
    }

    func testClosingASessionSendsADeleteWithTheToken() async throws {
        let transport = FakeTransport()
        transport.responses = [response(204)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).closeSession(session)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions/s1"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
    }

    func testClosingASessionTheCompanionNoLongerHasIsNotAnError() async throws {
        // The voice model may have ended it already ("fin"), or a newer session replaced it.
        let transport = FakeTransport()
        transport.responses = [response(404, json: #"{"error":"not_found"}"#)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)).closeSession(session)
    }

    func testClosingASessionAfterTheConnectionWasForgottenUsesTheConnectionThatOpenedIt() async throws {
        // "Oublier" while the companion opens the session deletes the token before the close.
        let transport = FakeTransport()
        transport.responses = [response(204)]

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore()).closeSession(session)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/sessions/s1"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
    }

    func testClosingASessionAfterPairingAgainUsesTheDeviceThatOpenedIt() async throws {
        // Pairing again with the same companion creates a new device, and the companion
        // closes a session only for the device that opened it.
        let transport = FakeTransport()
        transport.responses = [response(204)]
        var newDevice = paired
        newDevice.token = "new-device-token"

        try await CompanionClient(transport: transport, store: InMemoryConnectionStore(newDevice)).closeSession(session)

        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer device-token-1")
    }

    private func assertThrows(
        _ expected: CompanionError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? CompanionError, expected, file: file, line: line)
        }
    }
}
