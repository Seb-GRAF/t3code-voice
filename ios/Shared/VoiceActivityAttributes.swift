import ActivityKit
import Foundation

/// What the Live Activity of a voice conversation shows.
struct VoiceActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The user can talk: the Speaker button only works then, so it is only shown then.
        var live: Bool
        /// The call looks for its connection, for the first time or again.
        var connecting = false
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

/// Opens the app on a thread, without a call: on its card when it waits for the user.
struct ThreadLink: Equatable {
    /// Nil for the first one that waits.
    var id: String?
    /// The request of its agent to allow there.
    var allows: String?

    var url: URL {
        var parts = URLComponents(string: "t3voice://thread")!
        parts.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "allows", value: allows)]
            .filter { $0.value != nil }
        return parts.url!
    }
}

extension ThreadLink {
    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host == "thread" else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        self.init(id: value("id"), allows: value("allows"))
    }
}
