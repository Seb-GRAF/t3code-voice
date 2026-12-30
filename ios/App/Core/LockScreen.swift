import Foundation
import Observation

/// What waits for the user during a call, on the lock screen and in the Dynamic Island: the first of
/// the decisions, and its answer when one tap is enough. It works while the app is in the background,
/// where SwiftUI does not.
@MainActor
@Observable
final class LockScreen {
    typealias Need = VoiceActivityAttributes.Need

    private var stack: DecisionStack?
    /// The answer just left, for a moment.
    private var sent: Need?
    @ObservationIgnored private var isAnswering = false
    @ObservationIgnored private var call: Task<Void, Never>?

    private let store: ThreadStore
    private let session: VoiceSessionController
    private let settings: AppSettings
    private let isUnlocked: @MainActor () -> Bool
    /// The second value: something new waits.
    private let show: @MainActor (Need?, Bool) -> Void

    init(
        store: ThreadStore,
        session: VoiceSessionController,
        settings: AppSettings,
        isUnlocked: @escaping @MainActor () -> Bool,
        show: @escaping @MainActor (Need?, Bool) -> Void
    ) {
        (self.store, self.session, self.settings) = (store, session, settings)
        (self.isUnlocked, self.show) = (isUnlocked, show)
    }

    /// Runs as long as the app.
    func follow() async {
        await onChange(of: { [session] in session.state != .idle }) { inCall in
            call?.cancel()
            (stack, sent) = (inCall ? DecisionStack(store: store) : nil, nil)
            call = stack.map { stack in Task { await follow(stack) } }
        }
    }

    private func follow(_ stack: DecisionStack) async {
        async let cards: Void = onChange(of: { stack.news }) { _ in
            stack.update()
            while stack.cards.first?.settled != nil { stack.dropSettled() }
            await stack.readAhead()
        }
        async let front: Void = followFront(of: stack)
        async let answered: Void = onChange(of: { stack.answeredIds }) { _ in
            try? await Task.sleep(for: .seconds(2))
            await stack.readAnswered()
        }
        async let need: Void = followNeed()
        _ = await (cards, front, answered, need)
    }

    /// The thread that asks changes its question, or goes on, without waiting for the list.
    private func followFront(of stack: DecisionStack) async {
        var following: Task<Void, Never>?
        await onChange(of: { stack.cards.first?.id }) { _ in
            following?.cancel()
            following = Task { await stack.cards.first?.thread.follow() }
        }
        following?.cancel()
    }

    private func followNeed() async {
        var last: Need?
        await onChange(of: { self.need }) { need in
            show(need, last == nil && need != nil)
            last = need
        }
        show(nil, false)
    }

    /// Until the task is cancelled. `Observations` comes back for each write, also of the same value.
    private func onChange<Value: Equatable & Sendable>(
        of value: @escaping @MainActor @Sendable () -> Value,
        _ act: @MainActor (Value) async -> Void
    ) async {
        var last: Value?
        for await value in Observations(value) where value != last {
            last = value
            await act(value)
        }
    }

    private var need: Need? {
        if let sent { return sent }
        // It may be settled on the Mac meanwhile.
        guard !store.isLost, let stack, let thread = stack.cards.first?.thread, thread.status != .loading else { return nil }
        return Need(thread, others: stack.left - 1, previews: settings.previews, isUnlocked: isUnlocked())
    }

    // MARK: The buttons

    func answer(_ ask: String, with choice: Int) async {
        await settle(ask) { thread in
            guard case let .questions(_, questions) = thread.request else { return }
            await thread.answer(questions[0], with: [questions[0].options[choice].value])
        }
    }

    func refuse(_ ask: String) async {
        await settle(ask) { thread in
            guard case let .permission(permission) = thread.request else { return }
            await thread.decide(permission, allow: false)
        }
    }

    private func settle(_ ask: String, _ send: (OpenThread) async -> Void) async {
        // The Live Activity of a call that is over, after a crash.
        guard let stack else { return await session.end() }
        guard !isAnswering, let thread = stack.cards.first?.thread, !thread.isAnswering else { return }
        isAnswering = true
        defer { isAnswering = false }
        // The question may have been settled since it was drawn: only the Mac knows.
        guard (try? await thread.read()) != nil, thread.request?.id == ask else { return }
        let count = thread.answerCount
        await send(thread)
        guard thread.answerCount > count else {
            // It is said here, not when the app opens.
            store.problem = nil
            return
        }
        if case .hidden = need { sent = .sent(thread: nil) } else { sent = .sent(thread: thread.item?.title) }
        Task {
            try? await Task.sleep(for: .seconds(2))
            sent = nil
        }
    }

    /// "Autoriser", once the app is open.
    func allow(_ ask: String, of thread: OpenThread) async {
        guard (try? await thread.read()) != nil,
              case let .permission(permission) = thread.request, permission.id == ask
        else { return }
        await thread.decide(permission, allow: true)
    }
}

extension VoiceActivityAttributes.Need {
    @MainActor
    init(_ thread: OpenThread, others: Int, previews: Previews, isUnlocked: Bool) {
        guard previews == .always || previews == .whenUnlocked && isUnlocked else {
            self = .hidden(untilUnlocked: previews == .whenUnlocked)
            return
        }
        let (text, answers) = Self.asked(by: thread)
        self = .asks(.init(
            id: thread.request?.id ?? thread.id,
            threadId: thread.id,
            thread: thread.item?.title ?? "",
            text: text,
            answers: answers,
            others: others,
            problem: thread.answerProblem,
            isPrivate: previews == .whenUnlocked
        ))
    }

    /// Nobody answers what they cannot read to its end, in two lines. The letters of a command are wider.
    private static let longestQuestion = 80, longestCommand = 68
    /// The letters of all the choices in a row.
    private static let longestRow = 34

    @MainActor
    private static func asked(by thread: OpenThread) -> (String, VoiceActivityAttributes.Answers) {
        switch thread.request {
        case let .questions(_, questions):
            let question = questions[0], labels = question.options.map(\.label)
            let fits = questions.count == 1 && !question.multiSelect && (1...3).contains(labels.count)
                && question.text.count <= longestQuestion && labels.map(\.count).max()! * labels.count <= longestRow
            return (question.text, fits ? .choices(labels) : .inApp)
        case let .permission(permission):
            let text = permission.prompt ?? "L'agent demande ton accord"
            return (text, text.count <= longestCommand ? .permission : .inApp)
        case .answerInT3:
            return ("T3 Code a besoin d'un secret ou d'une connexion.", .inApp)
        case nil:
            return (thread.decisions?.next ?? "Attend ta réponse", .inApp)
        }
    }
}
