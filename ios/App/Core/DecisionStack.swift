import Foundation
import Observation

/// All that waits for the user, one thread after the other: they answer each one, or put it off.
@MainActor
@Observable
final class DecisionStack {
    struct Card: Identifiable {
        let thread: OpenThread
        /// How many answers it had when it came.
        fileprivate let answerCount: Int
        fileprivate var wasPutOff = false
        /// The cards with a smaller number lie over it.
        fileprivate(set) var depth = 0
        /// How it was settled without the user's answer here.
        fileprivate(set) var settled: String?

        var id: String { thread.id }

        /// A secret or a sign-in, that the user gives in T3.
        @MainActor var isForTheMac: Bool { DecisionStack.isForTheMac(thread) }
    }

    enum Exit: Equatable { case answered, putOff(toRight: Bool), settled }

    /// The first one is on screen, and the next one is ready under it.
    private(set) var cards: [Card] = []
    /// How the last card went away.
    private(set) var lastExit = Exit.answered
    /// Put off for the second time: they wait for the next stack.
    private var aside: Set<String> = []
    /// Answered here, with the request they had then. T3 says a little later that they do not wait any more.
    private var answered: [String: String] = [:]
    /// How many cards left the front.
    private var gone = 0
    private let store: ThreadStore

    /// `first` is the card that comes in front.
    init(store: ThreadStore, first: String? = nil) {
        self.store = store
        update()
        if let index = cards.firstIndex(where: { $0.id == first }) {
            cards.insert(cards.remove(at: index), at: 0)
            pileUp()
        }
    }

    /// Changes each time there is something to `update`.
    var news: [String] {
        store.waiting.map(\.id) + cards.map { card in
            let thread = card.thread
            return "\(thread.answerCount) \(thread.isAnswering) \(card.isForTheMac) \(thread.decisions == nil)"
        } + answered.keys.filter(asksAgain)
    }

    /// Changes with each answer.
    var answeredIds: [String] { answered.keys.sorted() }

    /// How many still wait, on screen or put off.
    var left: Int { rest.count }
    /// They all need a secret or a sign-in.
    var leftIsForTheMac: Bool { rest.allSatisfy { Self.isForTheMac(store.open($0)) } }

    private var rest: [ThreadStore.Waiting] { store.waiting.filter { answered[$0.id] == nil } }

    private static func isForTheMac(_ thread: OpenThread) -> Bool {
        if case .answerInT3 = thread.request { true } else { false }
    }

    func update() {
        let waiting = store.waiting, ids = Set(waiting.map(\.id)), front = cards.first?.id
        answered = answered.filter { ids.contains($0.key) && !asksAgain($0.key) }
        aside.formIntersection(ids)
        for card in cards where card.thread.answerCount > card.answerCount {
            answered[card.id] = card.thread.request?.id ?? ""
            lastExit = .answered
        }
        // The user left all its decisions for later, one by one.
        for card in cards where card.thread.decisions == nil && card.thread.item?.decisions.isEmpty == false {
            aside.insert(card.id)
        }
        cards.removeAll { answered[$0.id] != nil || aside.contains($0.id) || $0.id != front && !ids.contains($0.id) }
        if let card = cards.first, !ids.contains(card.id), !card.thread.isAnswering {
            // Once an answer is sent, the assistant goes on with the next thread at once.
            let isByVoice = card.id == store.sentByVoice || card.id == store.focus?.threadId
            cards[0].settled = isByVoice ? "Réglé à la voix" : "Réglé ailleurs"
        }
        for item in waiting where answered[item.id] == nil && !aside.contains(item.id) && !cards.contains(where: { $0.id == item.id }) {
            let thread = store.open(item)
            cards.append(Card(thread: thread, answerCount: thread.answerCount))
        }
        let next = cards.dropFirst()
        cards = cards.prefix(1) + next.filter { !$0.isForTheMac } + next.filter(\.isForTheMac)
        if let front, cards.first?.id != front { gone += 1 }
        pileUp()
    }

    private func asksAgain(_ id: String) -> Bool {
        guard let request = store.open(id).request?.id else { return false }
        return request != answered[id]
    }

    /// One that leaves the front stays over the others until it is away.
    private func pileUp() {
        for index in cards.indices { cards[index].depth = gone + index }
    }

    /// Puts the card on screen at the end, from where it comes back once. Nothing is sent.
    func putOff(toRight: Bool = false) {
        guard var card = cards.first, card.settled == nil else { return }
        cards.removeFirst()
        lastExit = .putOff(toRight: toRight)
        if card.wasPutOff || card.isForTheMac || cards.isEmpty {
            aside.insert(card.id)
        } else {
            card.wasPutOff = true
            cards.append(card)
        }
        gone += 1
        pileUp()
    }

    /// Takes away the card that was settled elsewhere, once the user has read it.
    func dropSettled() {
        guard cards.first?.settled != nil else { return }
        cards.removeFirst()
        lastExit = .settled
        gone += 1
        pileUp()
    }

    /// Reads the cards that are not on screen yet, to know which ones only the Mac can answer.
    func readAhead() async {
        for card in cards where card.thread.status == .loading { try? await card.thread.read() }
    }

    /// An agent can ask something else before the list says that it went on.
    func readAnswered() async {
        for id in answered.keys { try? await store.open(id).read() }
    }
}
