import Foundation
import Observation

/// Who has the floor.
enum Speaker: Equatable {
    case user
    case assistant
}

/// What the voice engine says it heard, word after word.
enum Transcript: Equatable {
    case started(turn: String, Speaker, String)
    case words(turn: String, String)
    case done(turn: String, Speaker, String)
}

/// What is said during the call, to show on screen. It stays in memory, and goes away with the
/// call: never log or store it.
@MainActor
@Observable
final class Captions {
    struct Turn: Equatable, Identifiable {
        let id: String
        let speaker: Speaker
        var text: String
        /// More words can come.
        var open: Bool
        /// The threads the assistant acted on or talked about since this turn.
        var threads: [String] = []
    }

    private(set) var turns: [Turn] = []
    // `turns` changes at each word. A view that needs less reads one of these.
    private(set) var isEmpty = true
    /// Who says something now.
    private(set) var speaker: Speaker?
    /// The threads the call named.
    private(set) var named: [String] = []

    var last: Turn? { turns.last }

    func read(_ transcript: Transcript) {
        switch transcript {
        case let .started(id, speaker, text):
            turns.append(Turn(id: id, speaker: speaker, text: text, open: true))
        case let .words(id, text):
            guard let index = index(of: id) else { return }
            turns[index].text += text
        case let .done(id, _, text):
            guard let index = index(of: id) else { return }
            turns[index].text = text
            turns[index].open = false
            // A noise makes a turn with no word in it.
            if text.allSatisfy(\.isWhitespace) { turns.remove(at: index) }
        }
        summarize()
    }

    private func summarize() {
        let speaker = turns.last.flatMap { $0.open ? $0.speaker : nil }
        if speaker != self.speaker { self.speaker = speaker }
        if turns.isEmpty != isEmpty { isEmpty = turns.isEmpty }
    }

    /// The assistant acts on a thread, or talks about it.
    func name(thread id: String) {
        guard !turns.isEmpty, turns.last(where: { !$0.threads.isEmpty })?.threads.last != id else { return }
        turns[turns.count - 1].threads.append(id)
        named.append(id)
    }

    /// What the user typed to the assistant.
    func typed(_ text: String) {
        turns.append(Turn(id: UUID().uuidString, speaker: .user, text: text, open: false))
        summarize()
    }

    func clear() {
        (turns, named) = ([], [])
        summarize()
    }

    private func index(of id: String) -> Int? {
        turns.lastIndex { $0.id == id }
    }
}

/// Reads the messages of the voice engine's data channel.
struct CallMessageReader {
    /// The assistant's last turn: its words come one by one, in events that name only the turn.
    private var assistantTurn: String?

    mutating func read(_ data: Data) -> [VoiceCallEvent] {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        switch message["type"] as? String {
        case "session.started": return [.sessionStarted]
        case "session.closed": return [.sessionClosed]
        case "delegation.created": return [.assistantActs]
        case "session.context.appended": return [.assistantLearns]
        case "turn.created":
            guard let turn = Turn(message["turn"]) else { return [] }
            if turn.speaker == .assistant { assistantTurn = turn.id }
            return [
                turn.speaker == .user ? .userSpeaks : .assistantSpeaks,
                .transcript(.started(turn: turn.id, turn.speaker, turn.text)),
            ]
        case "turn.delta":
            guard let id = message["turn_id"] as? String, let words = message["delta"] as? String else { return [] }
            return (id == assistantTurn ? [.assistantSpeaks] : []) + [.transcript(.words(turn: id, words))]
        case "turn.done":
            guard let turn = Turn(message["turn"]) else { return [] }
            return [.transcript(.done(turn: turn.id, turn.speaker, turn.text))]
        default: return []
        }
    }

    private struct Turn {
        let id: String
        let speaker: Speaker
        let text: String

        init?(_ json: Any?) {
            guard let json = json as? [String: Any], let id = json["id"] as? String else { return nil }
            self.id = id
            speaker = json["role"] as? String == "user" ? .user : .assistant
            text = json["transcript"] as? String ?? ""
        }
    }
}
