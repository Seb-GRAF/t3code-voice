import Foundation

/// One message of a thread. Its text grows while the agent writes it.
struct ThreadMessage: Decodable, Equatable, Identifiable {
    enum Role: String, Decodable { case user, assistant }

    struct Attachment: Decodable, Hashable, Identifiable {
        let id: String
        let name: String
        /// It left from this iPhone, which still has it.
        var photo: Photo?

        private enum CodingKeys: String, CodingKey { case id, name }
    }

    let id: String
    let role: Role
    /// Read once, where the event is decoded: away from the main thread.
    var text: Markdown
    var createdAt: Date
    var streaming: Bool
    /// Pictures the user attached.
    var attachments: [Attachment]
}

/// What an agent asks before it goes on.
enum AgentRequest: Decodable, Equatable, Identifiable {
    struct Question: Decodable, Equatable, Identifiable {
        struct Option: Decodable, Hashable {
            let label: String
            let value: String
        }

        let id: String
        let text: String
        let options: [Option]
        let multiSelect: Bool
        let allowsFreeAnswer: Bool
    }

    struct Permission: Decodable, Equatable {
        let id: String
        /// What the agent wants to do: a command, a file...
        let permission: String
        let prompt: String?
        let reason: String?
    }

    case questions(id: String, [Question])
    case permission(Permission)
    /// A secret or a sign-in: only T3 can answer it.
    case answerInT3(id: String)

    var id: String {
        switch self {
        case let .questions(id, _), let .answerInT3(id): id
        case let .permission(permission): permission.id
        }
    }

    private enum CodingKeys: String, CodingKey { case id, type, questions }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        switch try container.decode(String.self, forKey: .type) {
        case "questions": self = .questions(id: id, try container.decode([Question].self, forKey: .questions))
        case "permission": self = .permission(try Permission(from: decoder))
        default: self = .answerInT3(id: id)
        }
    }
}

struct MessagePage: Decodable {
    let messages: [ThreadMessage]
    let older: String?
}

/// What `GET /threads/:id/events` sends.
enum ThreadEvent: Equatable {
    struct Snapshot: Decodable, Equatable {
        let thread: ThreadItem
        let messages: [ThreadMessage]
        let older: String?
        let request: AgentRequest?
        let doing: String?
    }

    case snapshot(Snapshot)
    case message(ThreadMessage)
    case thread(ThreadItem)
    case request(AgentRequest?)
    case doing(String?)
}

/// What `GET /events` sends.
enum ListEvent: Equatable {
    case thread(ThreadItem)
    case removed(id: String)
    case focus(ThreadFocus)
}

/// When the agent gets a message written during its turn.
enum SendMode: String, Codable {
    /// After the turn.
    case queue
    /// Into the turn.
    case steer
}

/// The user's answers to an agent's questions, one question at a time.
struct QuestionAnswers: Equatable {
    let questions: [AgentRequest.Question]
    private(set) var values: [String: [String]] = [:]
    private(set) var photos: [String: [Photo]] = [:]

    init(_ questions: [AgentRequest.Question]) {
        self.questions = questions
    }

    /// The question to show: the first one without an answer.
    var next: AgentRequest.Question? {
        questions.first { values[$0.id] == nil }
    }

    mutating func answer(_ question: AgentRequest.Question, with values: [String], photos: [Photo]) {
        self.values[question.id] = values
        self.photos[question.id] = photos
    }

    func given(in request: String) -> [GivenAnswer] {
        questions.compactMap { question in
            values[question.id].map {
                GivenAnswer(question: GivenAnswer.key(of: question, in: request), values: $0, photos: photos[question.id]!)
            }
        }
    }

    /// Takes the answers of the last time the app ran.
    mutating func take(_ given: [GivenAnswer], in request: String) {
        for question in questions {
            guard let answer = given.first(where: { $0.question == GivenAnswer.key(of: question, in: request) }) else { continue }
            self.answer(question, with: answer.values, photos: answer.photos)
        }
    }

    /// Goes back to the question before the one on screen. Gives back the photos of its answer.
    @discardableResult
    mutating func undo() -> [Photo] {
        guard let last = questions.last(where: { values[$0.id] != nil }) else { return [] }
        values[last.id] = nil
        return photos.removeValue(forKey: last.id) ?? []
    }
}

/// The user's answers to the questions a finished run left open. They go to the agent as one
/// message, because the first message starts its next run.
struct DecisionAnswers: Equatable {
    private(set) var decisions: [String]
    private(set) var answers: [String] = []
    /// Those of each answer.
    private(set) var photos: [[Photo]] = []
    /// With several decisions, the agent must read which one each answer is for.
    private let quotes: Bool

    init(_ decisions: [String]) {
        self.decisions = decisions
        quotes = decisions.count > 1
    }

    /// The decision to show, or nil once each one has its answer.
    var next: String? {
        answers.count < decisions.count ? decisions[answers.count] : nil
    }

    mutating func answer(_ text: String, photos: [Photo]) {
        answers.append(text)
        self.photos.append(photos)
    }

    @discardableResult
    mutating func undo() -> [Photo] {
        answers.removeLast()
        return photos.removeLast()
    }

    var given: [GivenAnswer] {
        zip(decisions, zip(answers, photos)).map { GivenAnswer(question: GivenAnswer.key(of: $0), values: [$1.0], photos: $1.1) }
    }

    /// Takes the answers of the last time the app ran.
    mutating func take(_ given: [GivenAnswer]) {
        let taken = decisions.map { decision in given.first { $0.question == GivenAnswer.key(of: decision) } }
        guard let last = taken.lastIndex(where: { $0 != nil }) else { return }
        // One before it that has no answer was put off.
        decisions = decisions.indices.filter { $0 > last || taken[$0] != nil }.map { decisions[$0] }
        for case let answer? in taken { self.answer(answer.values[0], photos: answer.photos) }
    }

    /// Leaves the decision on screen for later: the agent hears nothing about it.
    mutating func putOff() {
        decisions.remove(at: answers.count)
    }

    /// What the agent reads.
    var message: String {
        guard quotes else { return answers[0] }
        return zip(decisions, answers).map { "> \($0)\n\n\($1)" }.joined(separator: "\n\n")
    }
}
