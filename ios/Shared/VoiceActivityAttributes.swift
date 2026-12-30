import ActivityKit
import Foundation

/// What the Live Activity of a voice conversation shows.
struct VoiceActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The user can talk: the Speaker button only works then, so it is only shown then.
        var live: Bool
        /// The voice goes to the iPhone speaker.
        var speaker: Bool
        /// `SessionState.label`: "Connexion…", "À l'écoute", "Micro fermé", "Reconnexion…", "En pause", "Fin…".
        var status: String
        /// Whether the microphone is muted: the lock screen then shows a crossed-out microphone.
        var muted: Bool
        /// What the orb is made of (`OrbMatter`): its pictures have this name.
        var matter: String
        /// What waits for the user in the threads.
        var need: Need?
    }

    enum Need: Codable, Hashable {
        case asks(Ask)
        /// The user does not want to show here what it is about.
        case hidden(untilUnlocked: Bool)
        /// The answer left. The thread has no name when it is hidden.
        case sent(thread: String?)
    }

    struct Ask: Codable, Hashable {
        /// The request it answers.
        let id: String
        /// The thread or the subagent that asks.
        let threadId: String
        let thread: String
        let text: String
        let answers: Answers
        /// How many others wait.
        let others: Int
        /// Why the last answer did not leave.
        let problem: String?
        /// The settings show it only while the iPhone is unlocked: it is not on a screen that dims.
        let isPrivate: Bool
    }

    enum Answers: Codable, Hashable {
        case choices([String])
        case permission
        /// Too much for a lock screen.
        case inApp
    }

    var startedAt: Date
}

/// Opens the app on one of the decisions, and allows what the agent asks there.
struct DecisionLink {
    /// Nil for the first one.
    var threadId: String?
    var allows: String?

    var url: URL {
        var parts = URLComponents(string: "t3voice://decision")!
        parts.queryItems = [URLQueryItem(name: "thread", value: threadId), URLQueryItem(name: "allows", value: allows)]
            .filter { $0.value != nil }
        return parts.url!
    }
}

extension DecisionLink {
    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host == "decision" else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        self.init(threadId: value("thread"), allows: value("allows"))
    }
}
