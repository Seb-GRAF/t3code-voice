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
    /// The first question it waits for, once T3 gave it. Nil for a permission.
    var asks: String?
    /// Why the last run failed.
    var error: String?
    /// The subagents at work for this thread, at any depth, the first started first.
    var agents: [Subagent]
    /// A subagent that takes no message: only the one it works for can write to it.
    var readOnly: Bool

    /// It stopped until the user answers, or one of its subagents did.
    var needsUser: Bool { state.waitsForUser || agents.contains(where: \.state.waitsForUser) }

    /// It works, or one of its subagents still does.
    var isAtWork: Bool { state == .running || !agents.isEmpty }

    /// The subagents, each one under the one that started it. Those that lead to the user come first.
    var agentRows: [SubagentRow] { agentRows(under: id, lines: []) }

    private func agentRows(under parentId: String, lines: [Bool]) -> [SubagentRow] {
        var children = agents.filter { $0.parentId == parentId }
        children = children.filter(needsUser) + children.filter { !needsUser($0) }
        return children.flatMap { agent in
            let lines = lines + [agent != children.last]
            let below = agentRows(under: agent.id, lines: lines)
            return [SubagentRow(agent: agent, lines: lines, hasChildren: !below.isEmpty)] + below
        }
    }

    private func needsUser(_ agent: Subagent) -> Bool {
        agent.state.waitsForUser || agents.contains { $0.parentId == agent.id && needsUser($0) }
    }

    /// What is known of a subagent before its own thread is read.
    func item(of agent: Subagent) -> ThreadItem {
        ThreadItem(
            id: agent.id,
            title: agent.title,
            project: project,
            state: agent.state,
            updatedAt: updatedAt,
            model: agent.model,
            branch: nil,
            decisions: [],
            asks: nil,
            error: nil,
            agents: [],
            readOnly: agent.readOnly
        )
    }
}

/// An agent at work for a thread, that the thread or another subagent started.
struct Subagent: Decodable, Hashable, Identifiable {
    let id: String
    /// Another subagent of the same thread, or the thread itself.
    let parentId: String
    var title: String
    var state: ThreadState
    var model: ModelChoice
    var startedAt: Date?
    /// See `ThreadItem.readOnly`.
    var readOnly: Bool
}

/// A subagent in the tree of its thread.
struct SubagentRow: Equatable, Identifiable {
    let agent: Subagent
    /// One for each level down to its own: whether another one follows at that level.
    let lines: [Bool]
    let hasChildren: Bool

    var id: String { agent.id }
}

struct ThreadPage: Decodable {
    let threads: [ThreadItem]
    /// The `before` of the next page, or nil on the last one.
    let older: String?
}

/// The thread the assistant just acted on or talks about.
struct ThreadFocus: Decodable, Equatable {
    let threadId: String
    let reason: String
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
        waiting = newest.filter(\.needsUser)
        running = newest.filter { !$0.needsUser && $0.isAtWork }
        var days: [(title: String, threads: [ThreadItem])] = []
        for thread in newest where !thread.needsUser && !thread.isAtWork {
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
