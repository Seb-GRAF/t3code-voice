import Foundation

/// What a T3 thread does, as the companion says it.
enum ThreadState: String, Decodable {
    case running
    case waitingForInput = "waiting_for_input"
    case waitingForApproval = "waiting_for_approval"
    case completed
    case failed
    case idle

    /// The agent stopped until the user answers.
    var waitsForUser: Bool { self == .waitingForInput || self == .waitingForApproval }

    var label: String {
        switch self {
        case .running: "En cours"
        case .waitingForInput: "Attend ta réponse"
        case .waitingForApproval: "Demande une autorisation"
        case .completed: "Terminé"
        case .failed: "Échec"
        case .idle: "Au repos"
        }
    }
}

/// Which agent and model work on a thread, and how hard they think.
struct ModelChoice: Codable, Hashable {
    /// Two accounts of the same agent have two instances.
    var instanceId: String
    var model: String
    /// Nil is the model's own default.
    var effort: String?

    /// The companion wants `effort` written, also when it is null.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(instanceId, forKey: .instanceId)
        try container.encode(model, forKey: .model)
        try container.encode(effort, forKey: .effort)
    }
}

/// One thread of T3, as the list shows it.
struct ThreadItem: Decodable, Hashable, Identifiable {
    struct Project: Decodable, Hashable {
        let id: String
        let title: String
    }

    let id: String
    var title: String
    /// Nil when T3 did not send the project.
    var project: Project?
    var state: ThreadState
    var updatedAt: Date
    var model: ModelChoice
    var branch: String?
    /// The questions a finished run left to the user, in spoken French.
    var decisions: [String]
    /// Why the last run failed.
    var error: String?
}

struct ThreadPage: Decodable {
    let threads: [ThreadItem]
    /// The `before` of the next page, or nil on the last one.
    let older: String?
}

/// The thread the assistant just acted on or talks about.
struct ThreadFocus: Decodable, Equatable {
    let threadId: String
}

/// The threads in the order the user needs them.
struct ThreadSections: Equatable {
    struct Day: Equatable, Identifiable {
        let title: String
        let threads: [ThreadItem]
        var id: String { title }
    }

    let waiting: [ThreadItem]
    let running: [ThreadItem]
    let days: [Day]

    init(_ threads: [ThreadItem], now: Date, calendar: Calendar = .current) {
        let newest = threads.sorted { $0.updatedAt > $1.updatedAt }
        waiting = newest.filter(\.state.waitsForUser)
        running = newest.filter { $0.state == .running }
        var days: [(title: String, threads: [ThreadItem])] = []
        for thread in newest where !thread.state.waitsForUser && thread.state != .running {
            let title = Self.day(of: thread.updatedAt, now: now, calendar: calendar)
            if days.last?.title == title {
                days[days.count - 1].threads.append(thread)
            } else {
                days.append((title, [thread]))
            }
        }
        self.days = days.map { Day(title: $0.title, threads: $0.threads) }
    }

    private static func day(of date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day!
        return switch days {
        case ...0: "Aujourd'hui"
        case 1: "Hier"
        case 2...6: "Ces derniers jours"
        default: "Plus ancien"
        }
    }
}
