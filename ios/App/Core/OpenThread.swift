import Foundation
import Observation

/// One thread as a conversation, kept up to date, and what the user does in it.
@MainActor
@Observable
final class OpenThread: Identifiable {
    /// A message the user sent, until T3 shows it in the thread.
    struct Outgoing: Equatable, Identifiable {
        enum Delay {
            /// The iPhone has no network. The message leaves as soon as it has.
            case offline
            /// The same, when only the companion does not answer.
            case macAway
            /// Too old to leave without the user.
            case old
            /// Somebody else wrote in the thread since: also for the user to decide.
            case threadWentOn
        }

        /// The one it has in the thread.
        let id: String
        let text: String
        let photos: [Photo]
        let mode: SendMode
        let model: ModelChoice?
        /// The open decisions that it answers.
        let decisions: [String]
        /// The agent was working: the message waits for its turn.
        fileprivate(set) var waitsForTurn: Bool
        fileprivate(set) var writtenAt: Date
        /// The last message of somebody else that the user could read.
        fileprivate var lastOfOthers: String?
        fileprivate(set) var delay: Delay?
        /// The companion took it.
        fileprivate(set) var isTaken = false

        /// It no longer leaves alone.
        var needsUser: Bool { delay == .old || delay == .threadWentOn }

        var leavesAlone: Bool { !isTaken && decisions.isEmpty && !needsUser }
    }

    let id: String
    /// The thread a subagent works for, or the subagent that started it.
    private(set) var parent: OpenThread?
    /// When a subagent started.
    private(set) var startedAt: Date?
    /// Where a thread that the user writes here starts. Its first message has its id.
    let startsIn: ModelCatalog.Project?
    /// T3 has the thread, or its first message has not left yet.
    private var hasStarted: Bool
    /// It did not start: the user writes it again.
    private(set) var isTakenBack = false
    private(set) var item: ThreadItem?
    /// Oldest first.
    private(set) var messages: [ThreadMessage] = []
    private(set) var outgoing: [Outgoing] = []
    private(set) var request: AgentRequest?
    /// What the agent does now, in a few French words.
    private(set) var doing: String?
    private(set) var status = FollowStatus.loading
    private(set) var older: String?

    /// What the user is writing, and the photos they add to it.
    var draft = ""
    var photos: [Photo] = []
    /// The model the next message changes to. Nil keeps the thread's own.
    var nextModel: ModelChoice?
    /// How far the user is in the agent's questions, and in its open decisions.
    var answers: QuestionAnswers?
    var decisions: DecisionAnswers?

    /// An answer is on its way: a second tap must not send another one.
    private(set) var isAnswering = false
    /// How many times all that the thread asked got its answer from here.
    private(set) var answerCount = 0
    /// Why the last answer did not arrive.
    private(set) var answerProblem: String?

    /// A message can wait this long for the companion and still leave alone.
    private static let longestWait: TimeInterval = 5 * 60
    private var leaving: Task<Void, Never>?
    /// The messages that the user sent from here.
    private var ownIds: Set<String> = []
    /// What the user writes as an answer, while it is on its way.
    private var leavingAnswer: (text: String, photos: [Photo])?
    /// The answers of the last time the app ran, until the thread is read.
    private var formerAnswers: [GivenAnswer] = []
    /// Their photos, by the id they have in T3.
    private var sentPhotos: [String: Photo] = [:]

    private var loadsOlder = false
    private let client: CompanionClient
    private let authenticator: Authenticator
    private unowned let store: ThreadStore

    init(
        id: String,
        item: ThreadItem?,
        startsIn: ModelCatalog.Project? = nil,
        client: CompanionClient,
        authenticator: Authenticator,
        store: ThreadStore
    ) {
        self.id = id
        self.item = item
        self.startsIn = startsIn
        hasStarted = startsIn == nil
        if startsIn != nil { status = .live }
        self.client = client
        self.authenticator = authenticator
        self.store = store
        decisions = Self.decisions(of: item)
    }

    /// Brings back what the user wrote here the last time the app ran.
    func take(_ kept: Kept.Thread, photos photo: (UUID) -> Photo) {
        (draft, photos, nextModel, ownIds) = (kept.text, kept.photos.map(photo), kept.model, kept.ownIds)
        formerAnswers = kept.answers.map { GivenAnswer(question: $0.question, values: $0.values, photos: $0.photos.map(photo)) }
        outgoing = kept.messages.map { message in
            Outgoing(
                id: message.id,
                text: message.text,
                photos: message.photos.map(photo),
                mode: message.mode,
                model: message.model,
                decisions: [],
                waitsForTurn: false,
                writtenAt: message.writtenAt,
                lastOfOthers: message.lastOfOthers,
                delay: .macAway
            )
        }
    }

    /// What T3 does not have yet, or nil.
    var kept: Kept.Thread? {
        let (text, photos) = leavingAnswer ?? (draft, photos)
        let messages = outgoing.filter { !$0.isTaken && $0.decisions.isEmpty }
        guard !text.isEmpty || !photos.isEmpty || !messages.isEmpty || !givenAnswers.isEmpty else { return nil }
        return Kept.Thread(
            startsIn: hasStarted ? nil : startsIn,
            text: text,
            photos: photos.map(\.id),
            model: nextModel,
            answers: givenAnswers.map { Kept.Answer(question: $0.question, values: $0.values, photos: $0.photos.map(\.id)) },
            messages: messages.map {
                Kept.Message(
                    id: $0.id,
                    text: $0.text,
                    photos: $0.photos.map(\.id),
                    mode: $0.mode,
                    model: $0.model,
                    writtenAt: $0.writtenAt,
                    lastOfOthers: $0.lastOfOthers
                )
            },
            ownIds: ownIds
        )
    }

    /// The last one is on its way with the others: until it arrives, it is what the user writes.
    private var givenAnswers: [GivenAnswer] {
        let given = request.flatMap { answers?.given(in: $0.id) } ?? decisions?.given ?? []
        return formerAnswers + (isAnswering ? given.dropLast() : given)
    }

    func works(for parent: OpenThread, since startedAt: Date?) {
        (self.parent, self.startedAt) = (parent, startedAt)
    }

    var isRunning: Bool { item?.state == .running }

    /// T3 has the thread, also when its answer about that did not arrive.
    var isInT3: Bool { hasStarted || store.thread(id) != nil }

    /// The next message answers the question on screen.
    var takesAnswer: Bool {
        answers?.next?.allowsFreeAnswer == true || request == nil && decisions?.next != nil
    }

    /// The model the next message goes to.
    var model: ModelChoice? { nextModel ?? item?.model ?? startsIn?.defaultModel }

    var pictures: [Picture] { messages.flatMap { $0.pictures(in: id) } }

    /// Follows the thread until the task is cancelled, when its screen goes away.
    func follow() async {
        for await isInT3 in Observations({ self.isInT3 }) where isInT3 { break }
        var delay = 1.0
        while !Task.isCancelled {
            do {
                for try await event in try await client.threadEvents(id) {
                    apply(event)
                    delay = 1
                }
            } catch {
                guard !Task.isCancelled else { return }
                if await store.isRefused(error) { return }
                status = .lost(
                    error as? CompanionError == .unexpected(status: 404)
                        ? "Ce thread n'existe plus."
                        : companionMessage(for: error)
                )
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 15)
        }
    }

    /// Reads the thread as it is now, without following it.
    func read() async throws {
        var events = try await client.threadEvents(id).makeAsyncIterator()
        guard let snapshot = try await events.next() else { throw CompanionError.unreachable }
        apply(snapshot)
    }

    func apply(_ event: ThreadEvent) {
        switch event {
        case let .snapshot(snapshot):
            (status, hasStarted) = (.live, true)
            show(snapshot.thread)
            let isFirst = messages.isEmpty
            let recent = snapshot.messages.map(withOwnPhotos)
            // Older messages the user loaded stay above.
            let ids = Set(recent.map(\.id))
            let kept = messages.prefix { !ids.contains($0.id) }
            if ids.isDisjoint(with: messages.map(\.id)) {
                (messages, older) = (recent, snapshot.older)
            } else {
                messages = kept + recent
            }
            // The user wrote before they could read anybody.
            for index in outgoing.indices where isFirst && outgoing[index].lastOfOthers == nil {
                outgoing[index].lastOfOthers = lastOfOthers
            }
            show(snapshot.request)
            // The others are for questions that do not wait any more.
            formerAnswers = []
            doing = snapshot.doing
        case let .message(message):
            let message = withOwnPhotos(message)
            if let index = messages.lastIndex(where: { $0.id == message.id }) {
                messages[index] = message
            } else {
                messages.append(message)
            }
        case let .thread(thread):
            show(thread)
        case let .request(request):
            show(request)
        case let .doing(doing):
            self.doing = doing
        }
    }

    func loadOlder() async {
        guard let older, !loadsOlder else { return }
        loadsOlder = true
        defer { loadsOlder = false }
        guard let page = try? await client.messages(of: id, before: older) else { return }
        messages = page.messages + messages
        self.older = page.older
    }

    /// Sends the draft. It waits when the companion does not answer.
    func send(mode: SendMode) async {
        write(draft.trimmingCharacters(in: .whitespacesAndNewlines), photos: photos, mode: mode)
        (draft, photos) = ("", [])
        await sendOutgoing()
    }

    /// Writes the message that starts the thread.
    func start(with draft: NewThread) {
        nextModel = draft.model
        write(draft.text.trimmingCharacters(in: .whitespacesAndNewlines), photos: draft.photos, mode: .queue, id: id)
    }

    /// The user still wants it to leave, in the thread as it is now.
    func sendAgain(_ message: Outgoing) async {
        change(message) { ($0.writtenAt, $0.lastOfOthers, $0.delay) = (store.now(), lastOfOthers, nil) }
        await sendOutgoing()
    }

    func cancel(_ message: Outgoing) {
        if outgoing.first(where: \.leavesAlone)?.id == message.id { leaving?.cancel() }
        takeBack(message)
    }

    /// Answers the question on screen with the draft.
    func sendAnswer() async {
        let (text, photos) = (draft, photos)
        leavingAnswer = (text, photos)
        defer { leavingAnswer = nil }
        (draft, self.photos) = ("", [])
        var words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty { words = photos.count == 1 ? "Voir la photo" : "Voir les photos" }
        let worked = if let question = answers?.next {
            await answer(question, with: [words], photos: photos)
        } else {
            await answerDecision(words, photos: photos)
        }
        if !worked { (draft, self.photos) = (text, photos) }
    }

    /// Sends what the user answered to each open decision, once the last one has its answer.
    /// False when that did not arrive.
    @discardableResult
    func answerDecision(_ text: String, photos: [Photo] = []) async -> Bool {
        decisions?.answer(text, photos: photos)
        return await sendDecisions()
    }

    func putOffDecision() async {
        decisions?.putOff()
        if decisions?.decisions.isEmpty == true { decisions = nil }
        await sendDecisions()
    }

    /// Goes back to the question before the one on screen.
    func goBack() {
        photos = (answers?.undo() ?? decisions?.undo() ?? []) + photos
    }

    @discardableResult
    private func sendDecisions() async -> Bool {
        guard let done = decisions, done.next == nil else { return true }
        // They stay on screen until T3 says that the agent goes on.
        let message = write(done.message, photos: Array(done.photos.joined()), mode: .queue, decisions: done.decisions)
        let worked = await deliver { try await post(message) }
        if !worked {
            outgoing.removeAll { $0.id == message.id }
            decisions?.undo()
        }
        return worked
    }

    private func deliver(_ send: () async throws -> Void) async -> Bool {
        (isAnswering, answerProblem) = (true, nil)
        let worked = await store.attempt(send)
        isAnswering = false
        if worked {
            answerCount += 1
            store.sentCount += 1
        } else {
            answerProblem = store.problem
        }
        return worked
    }

    /// Answers one question. The answers go out together, after the last one. False when they did
    /// not arrive.
    @discardableResult
    func answer(_ question: AgentRequest.Question, with values: [String], photos: [Photo] = []) async -> Bool {
        guard let request else { return false }
        answers?.answer(question, with: values, photos: photos)
        guard let done = answers, done.next == nil else { return true }
        let worked = await deliver {
            var attachments: [String: [PhotoAttachment]] = [:]
            for (question, photos) in done.photos where !photos.isEmpty { attachments[question] = try await photos.attachments }
            try await client.answer(request.id, of: id, with: done.values, attachments: attachments)
        }
        if !worked { answers?.undo() }
        return worked
    }

    /// Allowing asks for Face ID, like the start of a call: it lets the agent act on the Mac.
    func decide(_ permission: AgentRequest.Permission, allow: Bool) async {
        if allow, await !authenticator.authenticate(to: "Autoriser l'agent") { return }
        _ = await deliver { try await client.decide(permission.id, of: id, allow: allow) }
    }

    @discardableResult
    private func write(
        _ text: String,
        photos: [Photo],
        mode: SendMode,
        decisions: [String] = [],
        id: String = UUID().uuidString
    ) -> Outgoing {
        let message = Outgoing(
            id: id,
            text: text,
            photos: photos,
            mode: mode,
            model: nextModel,
            decisions: decisions,
            waitsForTurn: isRunning && mode == .queue,
            writtenAt: store.now(),
            lastOfOthers: lastOfOthers
        )
        outgoing.append(message)
        ownIds.insert(message.id)
        return message
    }

    /// One after the other, in the order the user wrote them. The first one of a new thread starts it:
    /// no other one leaves before it.
    func sendOutgoing() async {
        guard leaving == nil else { return }
        while let message = outgoing.first(where: { !isInT3 || $0.leavesAlone }), message.leavesAlone {
            leaving = Task { await leave(message) }
            await leaving?.value
        }
        leaving = nil
    }

    /// Tries until the companion has the message, or until only the user can say that it still goes.
    private func leave(_ message: Outgoing) async {
        var delay = 1.0
        // The user wrote it for the thread as it was: when it is late, the thread is read first.
        var isLate = message.delay != nil || !message.photos.allSatisfy(\.hasArrived)
        while outgoing.contains(where: { $0.id == message.id }) {
            do {
                _ = try await message.photos.attachments
                if isLate {
                    if isInT3 { try await read() }
                    // It had arrived, but not the answer to it.
                    guard outgoing.contains(where: { $0.id == message.id }) else { return }
                    if let doubt = doubt(about: message) { return change(message) { $0.delay = doubt } }
                    change(message) { $0.waitsForTurn = isRunning && $0.mode == .queue }
                }
                try await post(message)
                store.sentCount += 1
                return
            } catch {
                guard !Task.isCancelled else { return }
                guard canWorkLater(error) else {
                    takeBack(message)
                    return await store.tell(error)
                }
                isLate = true
                let doubt = doubt(about: message)
                change(message) { $0.delay = doubt ?? (isOffline(error) ? .offline : .macAway) }
                if doubt != nil { return }
            }
            await store.sleep(delay)
            delay = min(delay * 2, 4)
        }
    }

    /// Why a late message no longer leaves alone.
    private func doubt(about message: Outgoing) -> Outgoing.Delay? {
        // Before the thread is read, nobody knows. Its first reading tells which one was the last.
        let last = outgoing.first { $0.id == message.id }?.lastOfOthers
        if !messages.isEmpty, last != lastOfOthers { return .threadWentOn }
        return store.now().timeIntervalSince(message.writtenAt) < Self.longestWait ? nil : .old
    }

    private func post(_ message: Outgoing) async throws {
        let attachments = try await message.photos.attachments
        if let startsIn, message.id == id {
            try await client.startThread(
                ThreadStart(
                    id: id,
                    projectId: startsIn.id,
                    text: message.text,
                    attachments: attachments,
                    model: message.model
                )
            )
            hasStarted = true
        } else {
            try await client.send(
                NewMessage(
                    id: message.id,
                    text: message.text,
                    attachments: attachments,
                    mode: message.mode,
                    model: message.model,
                    decisions: message.decisions
                ),
                to: id
            )
        }
        // T3 sends the thread with its new model a little later.
        if let model = message.model { item?.model = model }
        if nextModel == message.model { nextModel = nil }
        change(message) { ($0.isTaken, $0.delay) = (true, nil) }
    }

    /// It comes back into the field, before what the user wrote there since. Without its first message,
    /// a thread does not start: all of it comes back.
    private func takeBack(_ message: Outgoing) {
        let startsThread = message.id == id, back = startsThread ? outgoing : [message]
        outgoing.removeAll(where: back.contains)
        draft = (back.map(\.text) + [draft]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        photos = back.flatMap(\.photos) + photos
        guard startsThread, let startsIn else { return }
        isTakenBack = true
        store.takeBack(self, first: NewThread(project: startsIn, model: message.model, text: message.text, photos: message.photos))
    }

    private func change(_ message: Outgoing, _ change: (inout Outgoing) -> Void) {
        guard let index = outgoing.firstIndex(where: { $0.id == message.id }) else { return }
        change(&outgoing[index])
    }

    private var lastOfOthers: String? {
        messages.last { $0.role == .user && !ownIds.contains($0.id) }?.id
    }

    /// A message from here has arrived. Its photos show at once, without a way back from the Mac.
    private func withOwnPhotos(_ message: ThreadMessage) -> ThreadMessage {
        var message = message
        if let index = outgoing.firstIndex(where: { $0.id == message.id }) {
            for (attachment, photo) in zip(message.attachments, outgoing.remove(at: index).photos) { sentPhotos[attachment.id] = photo }
        }
        for index in message.attachments.indices { message.attachments[index].photo = sentPhotos[message.attachments[index].id] }
        return message
    }

    private func show(_ thread: ThreadItem) {
        if thread.decisions != item?.decisions {
            decisions = Self.decisions(of: thread)
            decisions?.take(formerAnswers)
        }
        item = thread
    }

    private func show(_ request: AgentRequest?) {
        if request != self.request {
            answers = nil
            if case let .questions(id, questions) = request {
                answers = QuestionAnswers(questions)
                answers?.take(formerAnswers, in: id)
            }
        }
        self.request = request
    }

    private static func decisions(of thread: ThreadItem?) -> DecisionAnswers? {
        guard let thread, !thread.decisions.isEmpty else { return nil }
        return DecisionAnswers(thread.decisions)
    }
}
