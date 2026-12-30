// The list of threads and one open thread, kept up to date by the companion's events, and what
// the user sends from them.

import XCTest
@testable import T3Voice

@MainActor
final class ThreadStoreTests: XCTestCase {
    private let paired = CompanionConnection(
        companionURL: URL(string: "https://voice.example.com")!,
        token: "device-token-1"
    )
    private var transport: FakeTransport!
    private var authenticator: FakeAuthenticator!
    private var settings: AppSettings!
    private var refused = false
    private var store: ThreadStore!
    private var clock = Date(timeIntervalSince1970: 2_000_000)
    /// Runs while the store waits, like the network that comes back.
    private var whileAsleep: () -> Void = {}
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    /// Those of the times the app was closed.
    private var closed: [ThreadStore] = []

    override func setUp() async throws {
        transport = FakeTransport()
        authenticator = FakeAuthenticator()
        settings = newSettings()
        store = newStore()
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func newStore() -> ThreadStore {
        let number = closed.count
        return ThreadStore(
            client: CompanionClient(transport: transport, store: InMemoryConnectionStore(paired)),
            authenticator: authenticator,
            settings: settings,
            files: KeptFiles(folder: folder),
            onUnauthorized: { [unowned self] in refused = true },
            sleep: { [unowned self] seconds in
                // A closed app does nothing more.
                if closed.count > number { try? await Task.sleep(for: .seconds(3600)) }
                clock += seconds
                whileAsleep()
                await Task.yield()
            },
            now: { [unowned self] in clock }
        )
    }

    private func item(
        _ id: String,
        _ state: ThreadState = .completed,
        at minutes: Double = 0,
        title: String = "Titre",
        decisions: [String] = [],
        asks: String? = nil,
        agents: [Subagent] = []
    ) -> ThreadItem {
        ThreadItem(
            id: id,
            title: title,
            project: nil,
            state: state,
            updatedAt: Date(timeIntervalSince1970: 1_000_000 + minutes * 60),
            model: ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: nil),
            branch: nil,
            decisions: decisions,
            asks: asks,
            error: nil,
            agents: agents,
            readOnly: false
        )
    }

    private func agent(_ id: String, under parent: String, _ state: ThreadState = .running) -> Subagent {
        Subagent(
            id: id,
            parentId: parent,
            title: "Titre",
            state: state,
            model: ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: nil),
            startedAt: nil,
            readOnly: false
        )
    }

    private func message(_ id: String, _ text: String = "Bonjour", streaming: Bool = false) -> ThreadMessage {
        ThreadMessage(id: id, role: .assistant, text: Markdown(text), createdAt: Date(), streaming: streaming, attachments: [])
    }

    private func snapshot(
        _ item: ThreadItem,
        _ messages: [ThreadMessage] = [],
        older: String? = nil,
        request: AgentRequest? = nil
    ) -> ThreadEvent {
        .snapshot(.init(thread: item, messages: messages, older: older, request: request, doing: nil))
    }

    // MARK: The list

    func testWhatWaitsComesFirstThenWhatRunsThenTheRestByDay() {
        let calendar = Calendar(identifier: .gregorian)
        let day = 24.0 * 60
        let sections = ThreadSections(
            [
                item("old", at: 0), item("yesterday", .failed, at: 9 * day), item("asks", .waitingForInput, at: 1),
                item("today", .idle, at: 10 * day), item("runs", .running, at: 2), item("permission", .waitingForApproval, at: 5),
            ],
            now: item("now", at: 10 * day + 1).updatedAt,
            calendar: calendar
        )

        XCTAssertEqual(sections.waiting.map(\.id), ["permission", "asks"])
        XCTAssertEqual(sections.running.map(\.id), ["runs"])
        XCTAssertEqual(sections.days.map(\.title), ["Aujourd'hui", "Hier", "Plus ancien"])
        XCTAssertEqual(sections.days.map { $0.threads.map(\.id) }, [["today"], ["yesterday"], ["old"]])
    }

    func testAThreadIsWhereItsSubagentsNeedIt() {
        let sections = ThreadSections(
            [
                item("done"), item("works", agents: [agent("a", under: "works")]),
                item("asks", .running, agents: [agent("b", under: "asks"), agent("c", under: "b", .waitingForInput)]),
            ],
            now: item("now").updatedAt
        )

        XCTAssertEqual(sections.waiting.map(\.id), ["asks"])
        XCTAssertEqual(sections.running.map(\.id), ["works"])
        XCTAssertEqual(sections.days.map { $0.threads.map(\.id) }, [["done"]])
    }

    func testSiriSaysTheNamesAndTheFirstQuestion() {
        func answer(_ threads: ThreadItem...) -> String {
            spokenWaiting(in: threads, previews: .whenUnlocked, isUnlocked: true)
        }
        let menu = item("a", .waitingForInput, title: "Le menu", asks: "En bleu ?")
        let tests = item("b", .waitingForApproval, title: "Les tests")
        let map = item("c", .running, title: "La carte", agents: [agent("d", under: "c", .waitingForInput)])

        XCTAssertEqual(answer(item("z", .running)), "Rien ne t'attend.")
        XCTAssertEqual(answer(menu), "Un thread t'attend : « Le menu ». Il demande : En bleu ?")
        XCTAssertEqual(answer(map), "Un thread t'attend : « Titre ». Il attend ta réponse.")
        XCTAssertEqual(
            answer(tests, menu, map),
            "3 threads t'attendent : « Les tests », puis « Le menu », puis « Titre ». Le premier demande une autorisation."
        )
        XCTAssertEqual(
            answer(menu, tests, map, item("e", .waitingForInput, title: "Le logo")),
            "4 threads t'attendent. D'abord « Le menu », puis « Les tests », puis « Titre ». Le premier demande : En bleu ?"
        )
    }

    func testSiriSaysOnlyHowManyWaitWhenPreviewsAreHidden() {
        let asks = item("a", .waitingForInput, title: "Le menu", asks: "En bleu ?")
        XCTAssertEqual(
            spokenWaiting(in: [asks, asks], previews: .whenUnlocked, isUnlocked: false),
            "2 threads t'attendent. Déverrouille ton iPhone pour savoir lesquels."
        )
        XCTAssertEqual(
            spokenWaiting(in: [asks], previews: .never, isUnlocked: true),
            "Un thread t'attend. Ouvre T3 Voix pour savoir lequel."
        )
        XCTAssertEqual(
            spokenWaiting(in: [asks], previews: .always, isUnlocked: false),
            "Un thread t'attend : « Le menu ». Il demande : En bleu ?"
        )
    }

    func testEachSubagentIsUnderTheOneThatStartedItAndThoseThatLeadToTheUserAreFirst() {
        let rows = item("t", agents: [
            agent("a", under: "t"), agent("b", under: "t"), agent("a1", under: "a"),
            agent("b1", under: "b"), agent("b2", under: "b", .waitingForApproval),
        ]).agentRows

        XCTAssertEqual(rows.map(\.id), ["b", "b2", "b1", "a", "a1"])
        XCTAssertEqual(rows.map(\.lines), [[true], [true, true], [true, false], [false], [false, false]])
        XCTAssertEqual(rows.map(\.hasChildren), [true, false, false, true, false])
    }

    func testAChangedThreadMovesToItsPlaceAndARemovedOneGoes() {
        store.apply(.thread(item("a", at: 1)))
        store.apply(.thread(item("b", at: 2)))
        XCTAssertEqual(store.threads.map(\.id), ["b", "a"])

        store.apply(.thread(item("a", .running, at: 3)))
        XCTAssertEqual(store.threads.map(\.id), ["a", "b"])
        XCTAssertEqual(store.threads[0].state, .running)

        store.apply(.removed(id: "a"))
        XCTAssertEqual(store.threads.map(\.id), ["b"])
    }

    func testAnAgentThatStopsIsNews() {
        store.apply(.thread(item("a", .running, at: 1)))
        store.apply(.thread(item("b", at: 1)))
        XCTAssertNil(store.news)

        store.apply(.thread(item("a", .waitingForInput, at: 2)))
        XCTAssertEqual(store.news?.id, "a")
        store.apply(.thread(item("b", .running, at: 3)))
        XCTAssertEqual(store.news?.id, "a")
    }

    func testTheEventsOpenBeforeTheListIsReadSoThatNoChangeIsMissed() async {
        transport.streams = [["event: removed", #"data: {"id":"gone"}"#, ""]]
        transport.responses = [
            response(200, json: #"{"threads":[],"older":null}"#),
            response(200, json: #"{"agents":[],"projects":[],"defaultModel":null}"#),
        ]
        let following = Task { await store.follow() }
        while store.catalog == nil { await Task.yield() }
        following.cancel()

        XCTAssertEqual(transport.requests.map(\.url?.lastPathComponent), ["events", "threads", "models"])
        XCTAssertEqual(store.status, .live)
    }

    func testALinkLeadsToItsThreadOnceTheListIsReadAgain() async {
        transport.streams = [[]]
        transport.responses = [response(200, json: #"{"threads":[],"older":null}"#)]
        store.open(ThreadLink(id: "t1"))
        XCTAssertEqual(store.retries, 1)
        XCTAssertTrue(store.cameByLink)
        XCTAssertNil(store.destination)

        let following = Task { await store.follow() }
        while store.destination == nil { await Task.yield() }
        following.cancel()
        XCTAssertEqual(store.destination, ThreadLink(id: "t1"))
    }

    func testAnAppThatLeftTheScreenForgetsItsLink() async {
        store.open(ThreadLink(id: "t1"))
        store.leave()
        XCTAssertFalse(store.cameByLink)

        transport.streams = [[]]
        transport.responses = [
            response(200, json: #"{"threads":[],"older":null}"#),
            response(200, json: #"{"agents":[],"projects":[],"defaultModel":null}"#),
        ]
        let following = Task { await store.follow() }
        while store.status != .live { await Task.yield() }
        following.cancel()
        XCTAssertNil(store.destination)
    }

    func testALinkLeadsToAThreadAndToWhatItsAgentAsks() {
        let link = ThreadLink(id: "t1", allows: "r1&r2")
        XCTAssertEqual(ThreadLink(link.url), link)
        XCTAssertEqual(ThreadLink(URL(string: "t3voice://thread?id=t1")!), ThreadLink(id: "t1"))
        XCTAssertNil(ThreadLink(URL(string: "t3voice://pair?code=1")!))
    }

    func testTheAlertsAreInPauseOnlyOnceTheMacHeardIt() async {
        clock = Date(timeIntervalSince1970: 0)
        let end = clock + 3600
        var worked = await store.pauseAlerts(until: end)
        XCTAssertFalse(worked)
        XCTAssertNil(settings.alertsPausedUntil)

        transport.responses = [response(204)]
        worked = await store.pauseAlerts(until: end)
        XCTAssertTrue(worked)
        XCTAssertEqual(settings.alertsPausedUntil, end)
        XCTAssertEqual(transport.jsonBody(of: transport.requests.last!), ["until": "1970-01-01T01:00:00Z"])

        worked = await store.pauseAlerts(until: nil)
        XCTAssertFalse(worked)
        XCTAssertEqual(settings.alertsPausedUntil, end)

        transport.responses = [response(204)]
        worked = await store.pauseAlerts(until: nil)
        XCTAssertTrue(worked)
        XCTAssertNil(settings.alertsPausedUntil)
        XCTAssertEqual(transport.jsonBody(of: transport.requests.last!), ["until": "1970-01-01T00:00:00Z"])
    }

    func testAPauseOfTheAlertsEndsTomorrowMorningAtTheLatest() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
        func choices(at hour: Int, _ minute: Int) -> [String] {
            let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: hour, minute: minute))!
            return AlertPause.choices(at: now, calendar: calendar).map { pause in
                let end = calendar.dateComponents([.day, .hour, .minute], from: pause.end)
                return "\(pause.title) \(end.day!) \(end.hour!):\(end.minute!)"
            }
        }

        XCTAssertEqual(choices(at: 0, 30), ["1 heure 30 1:30", "Ce matin 30 8:0", "Ce soir 30 19:0"])
        XCTAssertEqual(choices(at: 7, 30), ["1 heure 30 8:30", "Ce soir 30 19:0", "Demain matin 31 8:0"])
        XCTAssertEqual(choices(at: 18, 30), ["1 heure 30 19:30", "Demain matin 31 8:0"])
    }

    func testTryingAgainShowsThatItLooksForTheMacUntilItAnswers() async {
        let following = Task { await store.follow() }
        while !store.isLost { await Task.yield() }
        following.cancel()

        await store.retry()
        XCTAssertTrue(store.isSearching)
        XCTAssertEqual(store.retries, 1)

        transport.streams = [[]]
        transport.responses = [
            response(200, json: #"{"threads":[],"older":null}"#),
            response(200, json: #"{"agents":[],"projects":[],"defaultModel":null}"#),
        ]
        let again = Task { await store.follow() }
        while store.status != .live { await Task.yield() }
        again.cancel()
        XCTAssertFalse(store.isSearching)
    }

    func testTheUsersOwnModelReplacesTheProjectsWhileT3OffersIt() async throws {
        let models = """
        {"agents":[{"instanceId":"codex","driver":"codex","name":"Codex","models":[
         {"model":"big","name":"Big","older":false,"efforts":[],"defaultEffort":null}]}],
         "projects":[{"id":"p1","title":"Menu","defaultModel":null}],"defaultModel":null}
        """
        transport.streams = [[]]
        transport.responses = [response(200, json: #"{"threads":[],"older":null}"#), response(200, json: models)]
        let following = Task { await store.follow() }
        while store.catalog == nil { await Task.yield() }
        following.cancel()
        transport.responses = [response(201), response(201), response(201)]
        let start = { [unowned self] (model: ModelChoice?) async throws -> NSDictionary? in
            let project = try XCTUnwrap(store.catalog?.projects.first)
            let thread = store.start(NewThread(project: project, model: model, text: "Refais le menu"))
            while !thread.isInT3 { await Task.yield() }
            let body = try XCTUnwrap(transport.requests.last?.httpBody)
            return try JSONSerialization.jsonObject(with: body) as? NSDictionary
        }

        settings.newThreadModel = ModelChoice(instanceId: "codex", model: "big", effort: "high")
        XCTAssertEqual(store.catalog?.projects.first?.defaultModel, settings.newThreadModel)
        let usual = try await start(nil)
        XCTAssertEqual(usual?["model"] as? NSDictionary, ["instanceId": "codex", "model": "big", "effort": "high"])
        let picked = try await start(ModelChoice(instanceId: "codex", model: "other", effort: nil))
        XCTAssertEqual((picked?["model"] as? NSDictionary)?["model"] as? String, "other")

        settings.newThreadModel = ModelChoice(instanceId: "codex", model: "gone", effort: nil)
        XCTAssertNil(store.catalog?.projects.first?.defaultModel)
        let gone = try await start(nil)
        XCTAssertEqual(gone?["model"] as? NSNull, NSNull())
    }

    func testARevokedIPhoneStopsFollowingAndSaysSo() async {
        transport.streams = [[]]
        transport.responses = [response(401)]

        await store.follow()

        XCTAssertTrue(refused)
    }

    func testASearchShowsTheLoadedThreadsFirstThenWhatTheCompanionFinds() async {
        store.apply(.thread(item("a", title: "Menu mobile")))
        store.apply(.thread(item("b", title: "Tests lents")))
        transport.responses = [response(200, json: #"{"threads":[],"older":null}"#)]
        transport.whileWaiting = { [unowned self] in XCTAssertEqual(store.found?.map(\.id), ["a"]) }

        await store.search(" menu ")
        XCTAssertEqual(store.found, [])

        await store.search("")
        XCTAssertNil(store.found)
    }

    // MARK: Server-sent events

    func testEventsAreCutAtTheEmptyLinesAndCommentsAreIgnored() {
        var parser = ServerEventParser()
        let lines = [": ping", "", "event: thread", "data: {\"a\":", "data: 1}", "", "event:doing", "data:x", ""]

        XCTAssertEqual(lines.compactMap { parser.read($0) }, [
            ServerEvent(name: "thread", data: "{\"a\":\n1}"),
            ServerEvent(name: "doing", data: "x"),
        ])
    }

    func testEachKindOfRequestIsRead() throws {
        let questions = try ThreadRoutesFixture.request(#"""
        {"id":"r1","type":"questions","questions":[{"id":"q1","text":"Lequel ?","options":[{"label":"Le menu","value":"menu"}],
         "multiSelect":false,"allowsFreeAnswer":true}]}
        """#)
        let permission = try ThreadRoutesFixture.request(
            #"{"id":"r2","type":"permission","permission":"git push","prompt":null,"reason":"Publier"}"#
        )

        guard case let .questions("r1", list) = questions else { return XCTFail("questions expected") }
        XCTAssertEqual(list.first?.options, [.init(label: "Le menu", value: "menu")])
        XCTAssertEqual(permission, .permission(.init(id: "r2", permission: "git push", prompt: nil, reason: "Publier")))
        XCTAssertEqual(try ThreadRoutesFixture.request(#"{"id":"r3","type":"answer_in_t3"}"#), .answerInT3(id: "r3"))
    }

    // MARK: An open thread

    func testAStreamedMessageGrowsInPlace() {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .running), [message("m1")]))

        thread.apply(.message(message("m2", "Je", streaming: true)))
        thread.apply(.message(message("m2", "Je regarde", streaming: true)))

        XCTAssertEqual(thread.messages.map(\.text.source), ["Bonjour", "Je regarde"])
    }

    func testAfterACutTheOlderMessagesAlreadyLoadedStay() async {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1"), [message("m2"), message("m3")], older: "c"))
        transport.responses = [response(200, json: """
        {"messages":[{"id":"m1","role":"user","text":"a","createdAt":"2026-10-26T10:00:00.000Z","streaming":false,"attachments":[]}],"older":null}
        """)]
        await thread.loadOlder()

        thread.apply(snapshot(item("t1"), [message("m3"), message("m4")], older: "d"))

        XCTAssertEqual(thread.messages.map(\.id), ["m1", "m2", "m3", "m4"])
        XCTAssertNil(thread.older)
    }

    func testASentMessageShowsAtOnceUntilTheThreadHasIt() async {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .running)))
        thread.draft = " Ajoute un test "
        transport.responses = [response(202)]
        transport.whileWaiting = { XCTAssertEqual(thread.outgoing.map(\.waitsForTurn), [true]) }

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.draft, "")
        XCTAssertEqual(thread.outgoing.map(\.text), ["Ajoute un test"])
        thread.apply(.message(message(thread.outgoing[0].id)))
        XCTAssertTrue(thread.outgoing.isEmpty)
    }

    func testARefusedMessageComesBackBeforeWhatTheUserWroteSince() async {
        let thread = store.open("t1")
        thread.draft = "Ajoute un test"
        transport.responses = [response(500)]
        transport.whileWaiting = { thread.draft = "Et un autre" }

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.draft, "Ajoute un test\n\nEt un autre")
        XCTAssertTrue(thread.outgoing.isEmpty)
        XCTAssertNotNil(store.problem)
    }

    // MARK: A message that waits

    private func others(_ id: String) -> ThreadMessage {
        ThreadMessage(id: id, role: .user, text: Markdown("Stop"), createdAt: Date(), streaming: false, attachments: [])
    }

    private func body(_ request: URLRequest) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
    }

    func testMessagesLeaveInOrderOnceTheCompanionAnswersAndTheThreadWasRead() async throws {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1"), [others("m1")]))
        thread.draft = "Un"
        whileAsleep = { [unowned self] in
            XCTAssertEqual(thread.outgoing.map(\.delay), [.macAway, nil])
            transport.streams = [snapshotLines("t1", messages: [("m1", "user"), ("m2", "assistant")])]
            transport.responses = [response(202), response(202)]
        }
        transport.whileWaiting = { [unowned self] in
            transport.whileWaiting = nil
            thread.draft = "Deux"
            await thread.send(mode: .queue)
        }

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.outgoing.map(\.isTaken), [true, true])
        XCTAssertEqual(transport.requests.map { $0.url!.lastPathComponent }, ["messages", "events", "messages", "messages"])
        let bodies = try [0, 2, 3].map { try body(transport.requests[$0]) }
        XCTAssertEqual(bodies.map { $0["text"] as? String }, ["Un", "Un", "Deux"])
        XCTAssertEqual(bodies[0]["commandId"] as? String, thread.outgoing[0].id)
        XCTAssertEqual(bodies[1]["commandId"] as? String, thread.outgoing[0].id)
        // The agent started to work meanwhile.
        XCTAssertEqual(thread.outgoing[0].waitsForTurn, true)
    }

    func testAMessageThatWaitedFiveMinutesLeavesOnlyWithTheUser() async throws {
        let thread = store.open("t1")
        let start = clock
        thread.draft = "Ajoute un test"

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.outgoing.map(\.delay), [.old])
        XCTAssertEqual(clock.timeIntervalSince(start), 300, accuracy: 5)
        XCTAssertEqual(store.sentCount, 0)

        transport.responses = [response(202)]
        await thread.sendAgain(thread.outgoing[0])
        XCTAssertEqual(thread.outgoing.map(\.isTaken), [true])
        XCTAssertEqual(store.sentCount, 1)
    }

    func testAllThatTheVoiceSendsToAThreadCounts() {
        for reason in ["asked", "message_sent", "message_sent", "answered", "announced"] {
            store.apply(.focus(ThreadFocus(threadId: "a", reason: reason)))
        }
        XCTAssertEqual(store.sentCount, 3)
    }

    func testALateMessageDoesNotLeaveAfterTheOneOfSomebodyElse() async {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1"), [others("m1")]))
        thread.draft = "Publie"
        whileAsleep = { [unowned self] in transport.streams = [snapshotLines("t1", messages: [("m1", "user"), ("m2", "user")])] }

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.outgoing.map(\.delay), [.threadWentOn])
        XCTAssertEqual(transport.requests.filter { $0.httpMethod == "POST" }.count, 1)
    }

    func testAMessageWrittenBeforeTheThreadWasReadLeavesAlone() async {
        let thread = store.open("t1")
        thread.draft = "Publie"
        whileAsleep = { [unowned self] in
            transport.streams = [snapshotLines("t1", messages: [("m1", "user")])]
            transport.responses = [response(202)]
        }

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.outgoing.map(\.isTaken), [true])
    }

    func testACancelledMessageGoesBackIntoTheFieldAndNeverLeaves() async {
        let thread = store.open("t1")
        thread.draft = "Publie"
        whileAsleep = { thread.cancel(thread.outgoing[0]) }

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.draft, "Publie")
        XCTAssertTrue(thread.outgoing.isEmpty)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testAThreadThatMayHaveStartedKeepsItsIdUntilTheUserChangesIt() async throws {
        var ids: [String] = []
        for text in ["Refais", "Refais", "Refais le menu"] {
            let thread = store.start(NewThread(project: menu, text: text))
            while thread.outgoing.first?.delay == nil { await Task.yield() }
            ids.append(thread.id)
            thread.cancel(thread.outgoing[0])
            XCTAssertEqual(store.newThread, NewThread(project: menu, text: text))
        }

        XCTAssertEqual(ids[0], ids[1])
        XCTAssertNotEqual(ids[1], ids[2])
    }

    private let menu = ModelCatalog.Project(id: "p1", title: "Menu", defaultModel: nil)

    func testWhatIsWrittenInANewThreadWaitsForItsFirstMessageAndComesBackWithIt() async throws {
        let thread = store.start(NewThread(project: menu, text: "Refais le menu"))
        while thread.outgoing[0].delay == nil { await Task.yield() }
        clock += 300
        while !thread.outgoing[0].needsUser { await Task.yield() }
        thread.draft = "En bleu"
        await thread.send(mode: .queue)
        XCTAssertEqual(Set(try transport.requests.map { try body($0)["text"] as? String }), ["Refais le menu"])

        thread.cancel(thread.outgoing[0])

        XCTAssertEqual(store.newThread?.text, "Refais le menu\n\nEn bleu")
        XCTAssertTrue(store.unlisted.isEmpty)
    }

    // MARK: When iOS closes the app

    /// The app is closed and opens again: only the files stay.
    private func openAgain() async {
        closed.append(store)
        let keeping = Task { [store] in await store!.keep() }
        try? await Task.sleep(for: .milliseconds(50))
        keeping.cancel()
        store = newStore()
        store.takeKept()
    }

    /// The id of the message, once it waits.
    private func sendWithoutTheMac(_ thread: OpenThread) async -> String {
        Task { await thread.send(mode: .queue) }
        while thread.outgoing.last?.delay == nil { await Task.yield() }
        return thread.outgoing[0].id
    }

    func testTheDraftsAreThereWhenTheAppOpensAgain() async throws {
        let first = AgentRequest.Question(id: "q1", text: "A ?", options: [], multiSelect: false, allowsFreeAnswer: true)
        let second = AgentRequest.Question(id: "q2", text: "B ?", options: [], multiSelect: false, allowsFreeAnswer: true)
        let asks = snapshot(item("asks", .waitingForInput), request: .questions(id: "r1", [first, second]))
        let ends = snapshot(item("ends", .waitingForInput, decisions: ["Le menu ?", "On publie ?", "En bleu ?"]))
        store.open("asks").apply(asks)
        store.open("ends").apply(ends)
        store.open("empty").apply(snapshot(item("empty")))
        store.newThread = NewThread(project: menu, text: "Refais", photos: [try photo()])
        let jpeg = await store.newThread?.photos[0].jpeg
        await store.open("asks").answer(first, with: ["oui"])
        store.open("asks").draft = "peut"
        await store.open("ends").putOffDecision()
        await store.open("ends").answerDecision("Demain")

        await openAgain()

        XCTAssertEqual(store.newThread?.text, "Refais")
        let kept = await store.newThread?.photos[0].jpeg
        XCTAssertNotNil(kept)
        XCTAssertEqual(kept, jpeg)
        store.open("asks").apply(asks)
        XCTAssertEqual(store.open("asks").answers?.values, ["q1": ["oui"]])
        XCTAssertEqual(store.open("asks").draft, "peut")
        store.open("ends").apply(ends)
        XCTAssertEqual(store.open("ends").decisions?.answers, ["Demain"])
        XCTAssertEqual(store.open("ends").decisions?.next, "En bleu ?")
    }

    func testAnAnswerOnItsWayIsADraftWhenTheAppOpensAgain() async throws {
        let ends = snapshot(item("t1", .waitingForInput, decisions: ["Le menu ?", "On publie ?"]))
        let thread = store.open("t1")
        thread.apply(ends)
        await thread.answerDecision("Oui")
        thread.draft = "Demain"
        transport.whileWaiting = { [unowned self] in await openAgain() }

        await thread.sendAnswer()

        store.open("t1").apply(ends)
        XCTAssertEqual(store.open("t1").decisions?.next, "On publie ?")
        XCTAssertEqual(store.open("t1").draft, "Demain")
    }

    func testAWaitingMessageLeavesOnceWithItsIdWhenTheAppOpensAgain() async throws {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1"), [others("m1")]))
        transport.responses = [response(202)]
        thread.draft = "Un"
        await thread.send(mode: .queue)
        let sent = thread.outgoing[0].id
        thread.apply(.message(others(sent)))
        thread.draft = "Deux"
        let id = await sendWithoutTheMac(thread)
        await openAgain()
        XCTAssertEqual(store.waitingMessages, 1)
        XCTAssertEqual(store.unlisted.map(\.id), ["t1"])

        // The user's own message is not the one of somebody else.
        transport.streams = [snapshotLines("t1", messages: [("m1", "user"), (sent, "user")])]
        transport.responses = [response(202)]
        await store.open("t1").sendOutgoing()

        XCTAssertEqual(store.open("t1").outgoing.map(\.isTaken), [true])
        let last = try body(XCTUnwrap(transport.requests.last))
        XCTAssertEqual(last["commandId"] as? String, id)
        XCTAssertEqual(last["text"] as? String, "Deux")
        await openAgain()
        XCTAssertEqual(store.waitingMessages, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "kept.json").path))
    }

    func testAMessageThatHadArrivedOrGotOldDoesNotLeaveWhenTheAppOpensAgain() async throws {
        for hasArrived in [true, false] {
            let name = "arrived: \(hasArrived)"
            store.open(name).draft = "Publie"
            let id = await sendWithoutTheMac(store.open(name))
            await openAgain()
            clock += 301
            let count = transport.requests.count

            transport.streams = [snapshotLines(name, messages: hasArrived ? [(id, "user")] : [])]
            await store.open(name).sendOutgoing()

            XCTAssertEqual(store.open(name).outgoing.map(\.delay), hasArrived ? [] : [.old])
            XCTAssertEqual(transport.requests.dropFirst(count).map(\.httpMethod), ["GET"])
        }
    }

    func testANewThreadStartsOnceWithItsIdWhenTheAppOpensAgain() async throws {
        let model = ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: "high")
        let thread = store.start(NewThread(project: menu, model: model, text: "Refais le menu", photos: [try photo()]))
        while thread.outgoing[0].delay == nil { await Task.yield() }
        await openAgain()
        XCTAssertEqual(store.unlisted.map(\.id), [thread.id])

        transport.uploads = [uploaded]
        transport.responses = [response(201)]
        await store.open(thread.id).sendOutgoing()

        let start = try body(XCTUnwrap(transport.requests.last))
        XCTAssertEqual(transport.requests.last?.url?.lastPathComponent, "threads")
        XCTAssertEqual(start["commandId"] as? String, thread.id)
        XCTAssertEqual(start["projectId"] as? String, "p1")
        XCTAssertEqual((start["model"] as? NSDictionary)?["effort"] as? String, "high")
        XCTAssertEqual((start["attachments"] as? NSArray)?.count, 1)
        XCTAssertEqual(store.sentCount, 1)
        store.apply(.thread(item(thread.id, .running)))
        XCTAssertTrue(store.unlisted.isEmpty)
        await openAgain()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testAForgottenMacLeavesNothingOnTheIPhone() async throws {
        store.open("t1").draft = "Publie"
        store.newThread = NewThread(project: menu, photos: [try photo()])
        _ = await store.newThread?.photos[0].jpeg
        await openAgain()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)

        store.forget()
        await openAgain()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertNil(store.newThread)
    }

    // MARK: Photos

    private let uploaded = response(201, json: #"{"type":"image","id":"a1","name":"photo.jpg","mimeType":"image/jpeg","sizeBytes":12}"#)

    private func photo() throws -> Photo {
        let data = try picture(width: 8, height: 4)
        return store.photo { data }
    }

    func testAMessageWaitsForItsPhotoAndKeepsItOnceItIsInTheThread() async throws {
        let thread = store.open("t1")
        let photo = try photo()
        thread.photos = [photo]
        whileAsleep = { [unowned self] in
            transport.uploads = [uploaded]
            transport.streams = [snapshotLines("t1")]
            transport.responses = [response(202)]
        }

        await thread.send(mode: .queue)

        XCTAssertTrue(thread.photos.isEmpty)
        XCTAssertEqual(thread.outgoing.map(\.isTaken), [true])
        let sent = try body(XCTUnwrap(transport.requests.last))
        XCTAssertEqual(sent["text"] as? String, "")
        XCTAssertEqual(sent["attachments"] as? NSArray, [
            ["type": "image", "id": "a1", "name": "photo.jpg", "mimeType": "image/jpeg", "sizeBytes": 12],
        ])

        // T3 gives the photo another id.
        var arrived = others(thread.outgoing[0].id)
        arrived.attachments = [.init(id: "b1", name: "photo.jpg")]
        thread.apply(.message(arrived))
        XCTAssertEqual(thread.pictures.map(\.source), [.photo(photo)])
        thread.apply(snapshot(item("t1"), [arrived]))
        XCTAssertEqual(thread.pictures.map(\.source), [.photo(photo)])
    }

    func testAPhotoThatCannotBeReadComesBackWithItsMessage() async {
        let thread = store.open("t1")
        thread.draft = "Regarde"
        thread.photos = [store.photo { nil }]

        await thread.send(mode: .queue)

        XCTAssertEqual(thread.draft, "Regarde")
        XCTAssertEqual(thread.photos.count, 1)
        XCTAssertEqual(store.problem, "Cette photo n'a pas pu être lue.")
    }

    func testAnAnswerWithAPhotoDoesNotWaitAndComesBackIntoTheField() async throws {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .waitingForInput, decisions: ["Quel bouton ?"])))
        let photo = try photo()
        while case .leaving = photo.state { await Task.yield() }
        thread.photos = [photo]

        await thread.sendAnswer()

        XCTAssertEqual(thread.photos, [photo])
        XCTAssertEqual(thread.decisions?.next, "Quel bouton ?")
        XCTAssertTrue(thread.outgoing.isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)
        photo.discard()
    }

    func testANewModelGoesWithTheNextMessageOnly() async {
        let thread = store.open("t1")
        thread.nextModel = ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: "high")
        thread.draft = "Continue"
        transport.responses = [response(202)]

        await thread.send(mode: .queue)

        XCTAssertNil(thread.nextModel)
    }

    func testAModelStaysChosenWhileItsMessageGoesOut() async {
        let high = ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: "high")
        let low = ModelChoice(instanceId: "codex", model: "gpt-5.5", effort: "low")
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .running)))
        thread.nextModel = high
        thread.draft = "Continue"
        transport.responses = [response(202), response(202)]

        await thread.send(mode: .queue)
        XCTAssertEqual(thread.model, high)

        thread.draft = "Encore"
        transport.whileWaiting = { thread.nextModel = low }
        await thread.send(mode: .queue)
        XCTAssertEqual(thread.nextModel, low)
    }

    // MARK: Read ahead

    private func snapshotLines(_ id: String, messages: [(id: String, role: String)] = []) -> [String] {
        let thread = #"{"id":"\#(id)","title":"Menu","project":null,"state":"running","updatedAt":"2026-12-29T10:00:00.000Z","model":{"instanceId":"codex","model":"gpt-5.5","effort":null},"branch":null,"decisions":[],"error":null,"agents":[],"readOnly":false}"#
        let messages = messages.map {
            #"{"id":"\#($0.id)","role":"\#($0.role)","text":"Bonjour","createdAt":"2026-12-29T10:00:00.000Z","streaming":false,"attachments":[]}"#
        }
        return ["event: snapshot", #"data: {"thread":\#(thread),"messages":[\#(messages.joined(separator: ","))],"older":null,"request":null,"doing":null}"#, ""]
    }

    func testOnlyTheThreadsInSightAreReadAheadAndAFailedOneLetsTheNextOneGo() async {
        for thread in [item("a", at: 3), item("b", at: 2), item("hidden", at: 1)] { store.apply(.thread(thread)) }
        store.onScreen = ["a", "b"]
        XCTAssertEqual(store.nextToPrepare(besides: nil) { _ in false }?.id, "a")
        XCTAssertEqual(store.nextToPrepare(besides: "a") { _ in false }?.id, "b")

        await store.readAhead(item("a", at: 3))
        XCTAssertEqual(store.open("a").status, .loading)
        XCTAssertEqual(store.nextToPrepare(besides: nil) { $0 == "a" }?.id, "b")

        transport.streams = [snapshotLines("b")]
        await store.readAhead(item("b", at: 2))
        XCTAssertEqual(store.open("b").status, .live)
        XCTAssertNil(store.nextToPrepare(besides: nil) { _ in true })
    }

    func testASubagentInSightIsReadAheadAndLeadsBackToTheOneThatStartedIt() {
        store.apply(.thread(item("t", .running, agents: [agent("a", under: "t"), agent("a1", under: "a")])))
        store.onScreen = ["t", "a1"]

        XCTAssertEqual(store.nextToPrepare(besides: "t") { _ in false }?.id, "a1")
        XCTAssertEqual(store.open("a1").parent?.id, "a")
        XCTAssertEqual(store.open("a1").parent?.parent?.id, "t")
    }

    func testAThreadIsReadAgainWhenItChangedAndARunningOneNotAllTheTime() async {
        let start = Date()
        store.onScreen = ["a"]
        await store.readAhead(item("a", at: 0), now: start)

        store.apply(.thread(item("a", .running, at: 1)))
        XCTAssertNil(store.nextToPrepare(besides: nil, now: start + 20) { _ in true })
        XCTAssertNotNil(store.nextToPrepare(besides: nil, now: start + 40) { _ in true })

        store.apply(.thread(item("a", .completed, at: 1)))
        XCTAssertNotNil(store.nextToPrepare(besides: nil, now: start + 20) { _ in true })
    }

    // MARK: One decision after the other

    private func waiting(_ id: String, _ request: AgentRequest?, at minutes: Double) -> OpenThread {
        let item = item(id, .waitingForApproval, at: minutes)
        store.apply(.thread(item))
        store.open(id).apply(snapshot(item, request: request))
        return store.open(id)
    }

    private func permission(_ id: String) -> AgentRequest.Permission {
        AgentRequest.Permission(id: id, permission: "git push", prompt: nil, reason: nil)
    }

    func testTheStackHasTheSubagentsThatWaitAndEndsWithWhatOnlyTheMacCanAnswer() {
        store.apply(.thread(item("t", .running, at: 5, agents: [agent("a", under: "t", .waitingForInput), agent("b", under: "t")])))
        _ = waiting("secret", .answerInT3(id: "r1"), at: 4)
        _ = waiting("push", .permission(permission("r2")), at: 3)

        let stack = DecisionStack(store: store)

        XCTAssertEqual(stack.cards.map(\.id), ["a", "push", "secret"])
        XCTAssertEqual(stack.left, 3)
        XCTAssertFalse(stack.leftIsForTheMac)
    }

    func testAnAnswerThatArrivesTakesTheCardAwayBeforeTheAgentGoesOn() async {
        let first = waiting("first", .permission(permission("r1")), at: 2)
        _ = waiting("second", .permission(permission("r2")), at: 1)
        let stack = DecisionStack(store: store)

        await first.decide(permission("r1"), allow: false)
        stack.update()
        XCTAssertEqual(stack.cards.map(\.id), ["first", "second"])
        XCTAssertNotNil(first.answerProblem)

        transport.responses = [response(204)]
        await first.decide(permission("r1"), allow: false)
        stack.update()
        XCTAssertEqual(stack.cards.map(\.id), ["second"])
        XCTAssertEqual(stack.left, 1)

        // T3 says that it goes on, then the agent asks something else.
        store.apply(.thread(item("first", .running, at: 3)))
        stack.update()
        store.apply(.thread(item("first", .waitingForInput, at: 4)))
        stack.update()
        XCTAssertEqual(stack.cards.map(\.id), ["second", "first"])
    }

    func testAnAgentThatAsksAgainAtOnceComesBack() async {
        let thread = waiting("a", .permission(permission("r1")), at: 1)
        let stack = DecisionStack(store: store)
        transport.responses = [response(204)]
        await thread.decide(permission("r1"), allow: false)
        stack.update()
        XCTAssertTrue(stack.cards.isEmpty)

        thread.apply(.request(.permission(permission("r2"))))
        stack.update()

        XCTAssertEqual(stack.cards.map(\.id), ["a"])
        XCTAssertEqual(stack.left, 1)
    }

    func testACardPutOffComesBackOnceAndSendsNothing() {
        _ = waiting("a", .permission(permission("r1")), at: 2)
        _ = waiting("b", .permission(permission("r2")), at: 1)
        let stack = DecisionStack(store: store)

        stack.putOff()
        XCTAssertEqual(stack.cards.map(\.id), ["b", "a"])
        XCTAssertLessThan(stack.cards[0].depth, stack.cards[1].depth)
        stack.putOff()
        stack.putOff()
        stack.update()
        XCTAssertEqual(stack.cards.map(\.id), ["b"])
        stack.putOff()
        stack.update()

        XCTAssertTrue(stack.cards.isEmpty)
        XCTAssertEqual(stack.left, 2)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testACardAnsweredElsewhereSaysItBeforeItLeavesAndTheOthersJustLeave() {
        _ = waiting("a", .permission(permission("r1")), at: 3)
        _ = waiting("b", .permission(permission("r2")), at: 2)
        _ = waiting("c", .permission(permission("r3")), at: 1)
        let stack = DecisionStack(store: store)

        store.apply(.focus(ThreadFocus(threadId: "a", reason: "answered")))
        store.apply(.focus(ThreadFocus(threadId: "c", reason: "asked")))
        store.apply(.thread(item("a", .running, at: 4)))
        store.apply(.thread(item("b", .running, at: 5)))
        stack.update()

        XCTAssertEqual(stack.cards.map(\.id), ["a", "c"])
        XCTAssertEqual(stack.cards[0].settled, "Réglé à la voix")
        stack.putOff()
        XCTAssertEqual(stack.cards.map(\.id), ["a", "c"])
        stack.dropSettled()
        stack.dropSettled()
        XCTAssertEqual(stack.cards.map(\.id), ["c"])
    }

    // MARK: Answering

    func testTheAnswersToAnAgentGoOutTogetherAfterTheLastQuestion() async throws {
        let first = AgentRequest.Question(id: "q1", text: "A ?", options: [], multiSelect: false, allowsFreeAnswer: true)
        let second = AgentRequest.Question(id: "q2", text: "B ?", options: [], multiSelect: true, allowsFreeAnswer: false)
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .waitingForInput), request: .questions(id: "r1", [first, second])))

        await thread.answer(first, with: ["oui"])
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(thread.answers?.next, second)

        transport.responses = [response(204)]
        await thread.answer(second, with: ["x", "y"])

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url, URL(string: "https://voice.example.com/threads/t1/requests/r1"))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: request.httpBody!) as? NSDictionary,
            ["answers": ["q1": ["oui"], "q2": ["x", "y"]], "attachments": NSDictionary()]
        )
        XCTAssertEqual(store.sentCount, 1)
    }

    func testAnswersThatCannotGoLeaveTheLastQuestionOnScreen() async {
        let question = AgentRequest.Question(id: "q1", text: "A ?", options: [], multiSelect: false, allowsFreeAnswer: true)
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .waitingForInput), request: .questions(id: "r1", [question])))

        await thread.answer(question, with: ["oui"])

        XCTAssertEqual(thread.answers?.next, question)
        XCTAssertNotNil(store.problem)
    }

    func testOpenDecisionsAreAnsweredOneByOneAndSentAsOneMessage() async {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .waitingForInput, decisions: ["On garde le menu ?", "On publie ?"])))

        await thread.answerDecision("Oui")
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(thread.decisions?.next, "On publie ?")

        transport.responses = [response(202)]
        await thread.answerDecision("Pas encore")

        XCTAssertNil(thread.decisions?.next)
        XCTAssertEqual(thread.answerCount, 1)
        XCTAssertEqual(thread.outgoing.map(\.text), ["> On garde le menu ?\n\nOui\n\n> On publie ?\n\nPas encore"])
    }

    func testADecisionPutOffIsNotInTheMessage() async {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .waitingForInput, decisions: ["On garde le menu ?", "Déverrouille ton iPhone."])))
        await thread.answerDecision("Oui")
        transport.responses = [response(202)]

        await thread.putOffDecision()

        XCTAssertNil(thread.decisions?.next)
        XCTAssertEqual(thread.answerCount, 1)
        XCTAssertEqual(thread.outgoing.map(\.text), ["> On garde le menu ?\n\nOui"])
    }

    func testTheOnlyDecisionPutOffSendsNothing() async {
        let thread = store.open("t1")
        thread.apply(snapshot(item("t1", .waitingForInput, decisions: ["Déverrouille ton iPhone."])))

        await thread.putOffDecision()

        XCTAssertNil(thread.decisions)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testAllowingAsksForFaceIDAndRefusingDoesNot() async throws {
        let permission = AgentRequest.Permission(id: "r1", permission: "git push", prompt: nil, reason: nil)
        let thread = store.open("t1")
        // The start of a call can go without it, not this.
        settings.asksFaceID = false
        authenticator.allows = false

        await thread.decide(permission, allow: true)
        XCTAssertTrue(transport.requests.isEmpty)

        transport.responses = [response(204), response(204)]
        await thread.decide(permission, allow: false)
        XCTAssertEqual(authenticator.askCount, 1)
        XCTAssertEqual(transport.jsonBody(of: transport.requests[0]), ["decision": "decline"])

        authenticator.allows = true
        await thread.decide(permission, allow: true)
        XCTAssertEqual(transport.jsonBody(of: transport.requests[1]), ["decision": "accept"])
    }

    // MARK: Models

    func testAnEffortStaysOnlyWhenTheNewModelHasIt() {
        let low = ModelCatalog.Effort(value: "low", label: "Léger"), high = ModelCatalog.Effort(value: "high", label: "Élevé")
        let big = ModelCatalog.Model(model: "big", name: "Big", older: false, efforts: [low, high], defaultEffort: "low")
        let small = ModelCatalog.Model(model: "small", name: "Small", older: false, efforts: [low], defaultEffort: "low")
        let agent = ModelCatalog.Agent(instanceId: "codex", driver: "codex", name: "Codex", models: [big, small])
        let catalog = ModelCatalog(agents: [agent], projects: [], defaultModel: nil)
        let current = ModelChoice(instanceId: "codex", model: "big", effort: "high")

        XCTAssertEqual(catalog.choice(small, of: agent, keepingEffortOf: current).effort, nil)
        XCTAssertEqual(catalog.choice(big, of: agent, keepingEffortOf: current).effort, "high")
        XCTAssertEqual(catalog.effort(of: ModelChoice(instanceId: "codex", model: "big", effort: nil)), low)
    }

    func testTheChosenOlderModelIsWithTheLatestOnes() {
        let models = [("new", false), ("old", true), ("older", true)].map {
            ModelCatalog.Model(model: $0.0, name: $0.0, older: $0.1, efforts: [], defaultEffort: nil)
        }
        let agent = ModelCatalog.Agent(instanceId: "claude", driver: "claude", name: "Claude", models: models)
        func shown(_ agentId: String) -> [[String]] {
            let (first, others) = agent.models(keeping: ModelChoice(instanceId: agentId, model: "older", effort: nil))
            return [first.map(\.model), others.map(\.model)]
        }

        XCTAssertEqual(shown("claude"), [["new", "older"], ["old"]])
        XCTAssertEqual(shown("claude-perso"), [["new"], ["old", "older"]])
    }
}

private enum ThreadRoutesFixture {
    static func request(_ json: String) throws -> AgentRequest {
        try CompanionClient.decoder.decode(AgentRequest.self, from: Data(json.utf8))
    }
}
