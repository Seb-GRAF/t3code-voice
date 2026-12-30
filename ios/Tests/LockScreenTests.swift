// What the lock screen shows of what waits for the user, and what a tap on it sends.

import XCTest
@testable import T3Voice

@MainActor
final class LockScreenTests: XCTestCase {
    private typealias Need = VoiceActivityAttributes.Need
    private typealias Question = AgentRequest.Question

    private let paired = CompanionConnection(companionURL: URL(string: "https://voice.example.com")!, token: "device-token-1")
    private var transport: FakeTransport!
    private var settings: AppSettings!
    private var store: ThreadStore!
    private var shown: [Need?] = []

    override func setUp() async throws {
        transport = FakeTransport()
        settings = newSettings()
        shown = []
        store = ThreadStore(
            client: CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)),
            authenticator: FakeAuthenticator(),
            settings: settings,
            onUnauthorized: {}
        )
    }

    private let item = ThreadItem(
        id: "t1", title: "Refaire le menu", project: nil, state: .waitingForInput, updatedAt: Date(timeIntervalSince1970: 0),
        model: ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: nil), branch: nil, decisions: [], error: nil,
        agents: [], readOnly: false
    )

    private func question(_ labels: [String], text: String = "Quelle police ?", severalAnswers: Bool = false) -> Question {
        Question(id: "q", text: text, options: labels.map { .init(label: $0, value: $0.lowercased()) }, multiSelect: severalAnswers, allowsFreeAnswer: true)
    }

    private func need(_ request: AgentRequest?, _ previews: Previews = .always, isUnlocked: Bool = false) -> Need {
        let thread = store.open("t1")
        thread.apply(.snapshot(.init(thread: item, messages: [], older: nil, request: request, doing: nil)))
        return Need(thread, others: 0, previews: previews, isUnlocked: isUnlocked)
    }

    private func answers(to request: AgentRequest?) -> VoiceActivityAttributes.Answers? {
        if case let .asks(ask) = need(request) { ask.answers } else { nil }
    }

    func testOnlyWhatOneTapAnswersAndTwoLinesHoldIsAnsweredThere() {
        XCTAssertEqual(answers(to: .questions(id: "r", [question(["Inter", "Fraunces"])])), .choices(["Inter", "Fraunces"]))
        XCTAssertEqual(answers(to: .permission(.init(id: "r", permission: "command", prompt: "npm run deploy", reason: nil))), .permission)

        let tooMuch: [AgentRequest?] = [
            .questions(id: "r", [question(["Oui", "Non"]), question(["Oui", "Non"])]),
            .questions(id: "r", [question(["16", "18"], severalAnswers: true)]),
            .questions(id: "r", [question(["1", "2", "3", "4"])]),
            .questions(id: "r", [question(["Oui", "Seulement sur les grands écrans"])]),
            .questions(id: "r", [question(["Oui", "Non"], text: String(repeating: "long ", count: 20))]),
            .questions(id: "r", [question([])]),
            .permission(.init(id: "r", permission: "command", prompt: String(repeating: "rm ", count: 30), reason: nil)),
            .answerInT3(id: "r"),
            nil,
        ]
        for request in tooMuch { XCTAssertEqual(answers(to: request), .inApp, "\(String(describing: request))") }
    }

    func testWhatIsHiddenNamesNeitherTheThreadNorTheQuestion() throws {
        let request = AgentRequest.questions(id: "r", [question(["Inter", "Fraunces"])])
        XCTAssertEqual(need(request, .whenUnlocked), .hidden(untilUnlocked: true))
        XCTAssertEqual(need(request, .never, isUnlocked: true), .hidden(untilUnlocked: false))
        guard case let .asks(ask) = need(request, .whenUnlocked, isUnlocked: true) else { return XCTFail() }
        XCTAssertEqual(ask.thread, "Refaire le menu")
        XCTAssertTrue(ask.isPrivate)
    }

    // MARK: The buttons

    /// What the Mac answers when it is asked for the thread.
    private func snapshotLines(request: String) -> [String] {
        let thread = #"{"id":"t1","title":"Refaire le menu","project":null,"state":"waiting_for_input","updatedAt":"2026-12-29T10:00:00.000Z","model":{"instanceId":"codex","model":"gpt-5.5","effort":null},"branch":null,"decisions":[],"error":null,"agents":[],"readOnly":false}"#
        return ["event: snapshot", #"data: {"thread":\#(thread),"messages":[],"older":null,"request":\#(request),"doing":null}"#, ""]
    }

    private func police(_ id: String) -> String {
        #"{"id":"\#(id)","type":"questions","questions":[{"id":"police","text":"Quelle police ?","options":[{"label":"Inter","value":"inter"},{"label":"Fraunces","value":"fraunces"}],"multiSelect":false,"allowsFreeAnswer":true}]}"#
    }

    /// A call, and the question of the thread on the lock screen.
    private func lockScreen() async -> LockScreen {
        let calls = FakeTransport()
        calls.responses = [response(201, json: #"{"sessionId":"s1","sdp":"v=0 answer"}"#)]
        let session = VoiceSessionController(
            client: CompanionClient(transport: calls, store: InMemoryConnectionStore(paired)),
            authenticator: FakeAuthenticator(), settings: settings, makeCall: { FakeVoiceCall() },
            feedback: FakeFeedback(), timeZone: "Europe/Paris"
        )
        settings.previews = .always
        store.apply(.thread(item))
        // The first card is read, then followed.
        transport.streams = [snapshotLines(request: police("r1")), snapshotLines(request: police("r1"))]
        let screen = LockScreen(store: store, session: session, settings: settings, isUnlocked: { true }) { [unowned self] need, _ in shown.append(need) }
        let following = Task { await screen.follow() }
        addTeardownBlock { following.cancel() }
        await session.start()
        while shown.last?.flatMap({ $0 }) == nil { await Task.yield() }
        while !transport.streams.isEmpty { await Task.yield() }
        return screen
    }

    func testATapSendsItsChoiceOnceTheMacSaidThatTheQuestionStillWaits() async {
        let screen = await lockScreen()
        transport.streams = [snapshotLines(request: police("r1"))]
        transport.responses = [response(204)]

        await screen.answer("r1", with: 1)

        let sent = transport.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(sent.map(\.url?.lastPathComponent), ["r1"])
        XCTAssertTrue(String(data: sent[0].httpBody!, encoding: .utf8)!.contains("fraunces"))
        while shown.last != .sent(thread: "Refaire le menu") { await Task.yield() }
    }

    func testATapOnAQuestionThatDoesNotWaitAnyMoreSendsNothing() async {
        let screen = await lockScreen()
        transport.streams = [snapshotLines(request: police("r2"))]

        await screen.answer("r1", with: 0)

        XCTAssertTrue(transport.requests.allSatisfy { $0.httpMethod != "POST" })
    }
}
