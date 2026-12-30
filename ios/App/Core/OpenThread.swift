import Foundation
import Observation

/// One thread as a conversation, kept up to date, and what the user does in it.
@MainActor
@Observable
final class OpenThread: Identifiable {
    /// A message the user sent, until T3 shows it in the thread.
    struct Outgoing: Equatable, Identifiable {
        let id: UUID
        let text: String
        let mode: SendMode
        /// The agent was working: the message waits for its turn.
        let waitsForTurn: Bool
        /// The id the message has in the thread, once the companion took it.
        var messageId: String?
    }

    let id: String
    /// The thread a subagent works for, or the subagent that started it.
    let parent: OpenThread?
    /// When a subagent started.
    let startedAt: Date?
    private(set) var item: ThreadItem?
    /// Oldest first.
    private(set) var messages: [ThreadMessage] = []
    private(set) var outgoing: [Outgoing] = []
    private(set) var request: AgentRequest?
    /// What the agent does now, in a few French words.
    private(set) var doing: String?
    private(set) var status = FollowStatus.loading
    private(set) var older: String?

    /// What the user is writing.
    var draft = ""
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

    private var loadsOlder = false
    private let client: CompanionClient
    private let authenticator: Authenticator
    private unowned let store: ThreadStore

    init(
        id: String,
        item: ThreadItem?,
        parent: OpenThread? = nil,
        startedAt: Date? = nil,
        client: CompanionClient,
        authenticator: Authenticator,
        store: ThreadStore
    ) {
        self.id = id
        self.item = item
        self.parent = parent
        self.startedAt = startedAt
        self.client = client
        self.authenticator = authenticator
        self.store = store
        decisions = Self.decisions(of: item)
    }

    var isRunning: Bool { item?.state == .running }

    /// The next message answers the question on screen.
    var takesAnswer: Bool {
        answers?.next?.allowsFreeAnswer == true || request == nil && decisions?.next != nil
    }

    /// The model the next message goes to.
    var model: ModelChoice? { nextModel ?? item?.model }

    var pictures: [Picture] { messages.flatMap { $0.pictures(in: id) } }

    /// Follows the thread until the task is cancelled, when its screen goes away.
    func follow() async {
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
    func read() async {
        guard let events = try? await client.threadEvents(id) else { return }
        var first = events.makeAsyncIterator()
        if let snapshot = try? await first.next() { apply(snapshot) }
    }

    func apply(_ event: ThreadEvent) {
        switch event {
        case let .snapshot(snapshot):
            status = .live
            show(snapshot.thread)
            // Older messages the user loaded stay above.
            let ids = Set(snapshot.messages.map(\.id))
            let kept = messages.prefix { !ids.contains($0.id) }
            if ids.isDisjoint(with: messages.map(\.id)) {
                (messages, older) = (snapshot.messages, snapshot.older)
            } else {
                messages = kept + snapshot.messages
            }
            snapshot.messages.forEach(clearOutgoing)
            show(snapshot.request)
            doing = snapshot.doing
        case let .message(message):
            if let index = messages.lastIndex(where: { $0.id == message.id }) {
                messages[index] = message
            } else {
                messages.append(message)
                clearOutgoing(message)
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

    /// Sends the draft. It comes back into the field when it could not go.
    func send(mode: SendMode) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        if await !send(text, mode: mode) { draft = text }
    }

    /// Sends what the user answered to each open decision, once the last one has its answer.
    func answerDecision(_ text: String) async {
        decisions?.answer(text)
        await sendDecisions()
    }

    func putOffDecision() async {
        decisions?.putOff()
        if decisions?.decisions.isEmpty == true { decisions = nil }
        await sendDecisions()
    }

    private func sendDecisions() async {
        guard let done = decisions, done.next == nil else { return }
        // They stay on screen until T3 says that the agent goes on.
        if await !deliver({ await send(done.message, mode: .queue) }) { decisions?.undo() }
    }

    private func deliver(_ send: () async -> Bool) async -> Bool {
        (isAnswering, answerProblem) = (true, nil)
        let worked = await send()
        isAnswering = false
        if worked { answerCount += 1 } else { answerProblem = store.problem }
        return worked
    }

    /// Answers one question. The answers go out together, after the last one.
    func answer(_ question: AgentRequest.Question, with values: [String]) async {
        guard let request else { return }
        answers?.answer(question, with: values)
        guard let done = answers, done.next == nil else { return }
        if await !deliver({ await store.attempt { try await client.answer(request.id, of: id, with: done.values) } }) {
            answers?.undo()
        }
    }

    /// Allowing asks for Face ID, like the start of a call: it lets the agent act on the Mac.
    func decide(_ permission: AgentRequest.Permission, allow: Bool) async {
        if allow, await !authenticator.authenticate(to: "Autoriser l'agent") { return }
        _ = await deliver { await store.attempt { try await client.decide(permission.id, of: id, allow: allow) } }
    }

    private func send(_ text: String, mode: SendMode) async -> Bool {
        let sent = Outgoing(id: UUID(), text: text, mode: mode, waitsForTurn: isRunning && mode == .queue)
        let model = nextModel
        outgoing.append(sent)
        let worked = await store.attempt {
            let messageId = try await client.send(text, to: id, mode: mode, model: model)
            // T3 sends the thread with its new model a little later.
            if let model { item?.model = model }
            if nextModel == model { nextModel = nil }
            // T3 can show the message before the companion's answer arrives.
            if messages.contains(where: { $0.id == messageId }) {
                outgoing.removeAll { $0.id == sent.id }
            } else if let index = outgoing.firstIndex(where: { $0.id == sent.id }) {
                outgoing[index].messageId = messageId
            }
        }
        if !worked { outgoing.removeAll { $0.id == sent.id } }
        return worked
    }

    private func clearOutgoing(_ message: ThreadMessage) {
        outgoing.removeAll { $0.messageId == message.id }
    }

    private func show(_ thread: ThreadItem) {
        if thread.decisions != item?.decisions { decisions = Self.decisions(of: thread) }
        item = thread
    }

    private func show(_ request: AgentRequest?) {
        if request != self.request {
            if case let .questions(_, questions) = request { answers = QuestionAnswers(questions) } else { answers = nil }
        }
        self.request = request
    }

    private static func decisions(of thread: ThreadItem?) -> DecisionAnswers? {
        guard let thread, !thread.decisions.isEmpty else { return nil }
        return DecisionAnswers(thread.decisions)
    }
}
