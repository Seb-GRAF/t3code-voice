import Foundation

/// The companion's routes about threads, models, pictures, the plan and its voices.
extension CompanionClient {
    func threads(search: String = "", before: String? = nil) async throws -> ThreadPage {
        var query: [URLQueryItem] = []
        if !search.isEmpty { query.append(URLQueryItem(name: "q", value: search)) }
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        return try await get("threads", query: query)
    }

    func models() async throws -> ModelCatalog {
        try await get("models")
    }

    /// It takes about a second: the companion asks Codex.
    func planLeft() async throws -> PlanLeft {
        try await get("quota")
    }

    /// It takes about a second too.
    func voices() async throws -> VoiceList {
        try await get("voices")
    }

    /// Changes the voice of the ChatGPT account.
    func choose(_ voiceId: String) async throws {
        let response = try await sendWithToken(
            method: "PUT",
            path: "voices/selected",
            body: JSONEncoder().encode(["id": voiceId]),
            connection: storedConnection()
        )
        guard response.status == 204 else { throw commonError(response) }
    }

    func messages(of threadId: String, before: String) async throws -> MessagePage {
        try await get("\(address(of: threadId))/messages", query: [URLQueryItem(name: "before", value: before)])
    }

    /// The changes of the threads, for as long as the caller reads them.
    func listEvents() async throws -> AsyncThrowingStream<ListEvent, Error> {
        try await events("events") { event in
            switch event.name {
            case "thread": .thread(try decode(event))
            case "removed": .removed(id: try (decode(event) as Removed).id)
            case "focus": .focus(try decode(event))
            default: nil
            }
        }
    }

    /// One thread, then its changes, for as long as the caller reads them.
    func threadEvents(_ threadId: String) async throws -> AsyncThrowingStream<ThreadEvent, Error> {
        try await events("\(address(of: threadId))/events") { event in
            switch event.name {
            case "snapshot": .snapshot(try decode(event))
            case "message": .message(try decode(event))
            case "thread": .thread(try decode(event))
            case "request": .request(try (decode(event) as RequestChange).request)
            case "doing": .doing(try (decode(event) as DoingChange).doing)
            default: nil
            }
        }
    }

    /// The companion gives the message the id of `message`, and takes that id once.
    func send(_ message: NewMessage, to threadId: String) async throws {
        _ = try await post("\(address(of: threadId))/messages", message)
    }

    /// The new thread has the id of `start`. The companion takes that id once.
    func startThread(_ start: ThreadStart) async throws {
        _ = try await post("threads", start)
    }

    func upload(_ jpeg: Data, name: String, onProgress: @escaping (Double) -> Void) async throws -> PhotoAttachment {
        let connection = try storedConnection()
        var request = request("attachments", query: [URLQueryItem(name: "name", value: name)], on: connection)
        request.httpMethod = "POST"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        let response = try await transport.upload(jpeg, with: request, onProgress: onProgress)
        try storeNewToken(response.headers, of: connection)
        guard response.status == 201 else { throw commonError(response) }
        return try JSONDecoder().decode(PhotoAttachment.self, from: response.body)
    }

    func deleteUpload(_ id: String) async throws {
        let response = try await sendWithToken(method: "DELETE", path: "attachments/\(segment(id))", connection: storedConnection())
        guard response.status == 204 else { throw commonError(response) }
    }

    func stop(_ threadId: String) async throws {
        _ = try await post("\(address(of: threadId))/stop")
    }

    /// The user is done with the thread: its open decisions close.
    func settle(_ threadId: String) async throws {
        _ = try await post("\(address(of: threadId))/settle")
    }

    func answer(
        _ requestId: String,
        of threadId: String,
        with answers: [String: [String]],
        attachments: [String: [PhotoAttachment]]
    ) async throws {
        _ = try await post(
            "\(address(of: threadId))/requests/\(segment(requestId))",
            RequestAnswers(answers: answers, attachments: attachments)
        )
    }

    func decide(_ requestId: String, of threadId: String, allow: Bool) async throws {
        _ = try await post("\(address(of: threadId))/requests/\(segment(requestId))", ["decision": allow ? "accept" : "decline"])
    }

    /// The request that loads a picture, or nil when this iPhone has it. Only the companion gets the token.
    func request(for picture: PictureSource) throws -> URLRequest? {
        let connection = try storedConnection()
        switch picture {
        case let .web(url):
            return URLRequest(url: url)
        case let .file(threadId, path):
            return self.request("\(address(of: threadId))/image", query: [URLQueryItem(name: "path", value: path)], on: connection)
        case let .attachment(threadId, id):
            return self.request("\(address(of: threadId))/image", query: [URLQueryItem(name: "attachment", value: id)], on: connection)
        case .photo:
            return nil
        }
    }

    private func address(of threadId: String) -> String {
        "threads/\(segment(threadId))"
    }

    /// T3's ids hold characters that mean something in an address, such as ":" and "%3A".
    private func segment(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~")))!
    }

    private func get<Answer: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Answer {
        let response = try await sendWithToken(method: "GET", path: path, query: query, connection: storedConnection())
        guard response.status == 200 else { throw commonError(response) }
        return try Self.decoder.decode(Answer.self, from: response.body)
    }

    private func post(_ path: String, _ body: some Encodable = [String: String]()) async throws -> HTTPResponse {
        let response = try await sendWithToken(
            method: "POST",
            path: path,
            body: JSONEncoder().encode(body),
            connection: storedConnection()
        )
        guard (200..<300).contains(response.status) else { throw commonError(response) }
        return response
    }

    private func events<Event>(
        _ path: String,
        read: @escaping (ServerEvent) throws -> Event?
    ) async throws -> AsyncThrowingStream<Event, Error> {
        let connection = try storedConnection()
        let stream = try await transport.stream(request(path, on: connection))
        try storeNewToken(stream.headers, of: connection)
        guard stream.status == 200 else {
            var body = Data()
            for try await line in stream.lines { body.append(Data(line.utf8)) }
            throw commonError(HTTPResponse(status: stream.status, headers: stream.headers, body: body))
        }
        return AsyncThrowingStream { continuation in
            let reading = Task {
                var parser = ServerEventParser()
                do {
                    for try await line in stream.lines {
                        if let event = try parser.read(line).flatMap(read) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }

    private func decode<Value: Decodable>(_ event: ServerEvent) throws -> Value {
        try Self.decoder.decode(Value.self, from: Data(event.data.utf8))
    }

    /// Dates come as JavaScript writes them, with milliseconds.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try Date(decoder.singleValueContainer().decode(String.self), strategy: .iso8601.year().month().day()
                .time(includingFractionalSeconds: true))
        }
        return decoder
    }()
}

/// What is left of the ChatGPT plan, in percents. A window the plan does not have is nil.
struct PlanLeft: Decodable, Equatable {
    let fiveHourPercentLeft: Int?
    let weekPercentLeft: Int?
    /// Under this share, no call opens.
    let callsStopUnder: Int?
}

private struct Removed: Decodable { let id: String }
private struct RequestChange: Decodable { let request: AgentRequest? }
private struct DoingChange: Decodable { let doing: String? }

private struct RequestAnswers: Encodable {
    let answers: [String: [String]]
    let attachments: [String: [PhotoAttachment]]
}

/// The companion wants `model` written, also when it is null: Swift leaves it out by itself.
struct NewMessage: Encodable {
    let id: String
    let text: String
    let attachments: [PhotoAttachment]
    let mode: SendMode
    let model: ModelChoice?
    /// The open decisions that the text answers. The companion refuses it when one is closed.
    let decisions: [String]

    private enum CodingKeys: String, CodingKey { case id = "commandId", text, attachments, mode, model, decisions }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(text, forKey: .text)
        try container.encode(attachments, forKey: .attachments)
        try container.encode(mode, forKey: .mode)
        try container.encode(model, forKey: .model)
        // Without any, the message does not answer a decision.
        if !decisions.isEmpty { try container.encode(decisions, forKey: .decisions) }
    }
}

struct ThreadStart: Encodable, Equatable {
    var id: String
    let projectId: String
    let text: String
    let attachments: [PhotoAttachment]
    let model: ModelChoice?

    private enum CodingKeys: String, CodingKey { case id = "commandId", projectId, text, attachments, model }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(projectId, forKey: .projectId)
        try container.encode(text, forKey: .text)
        try container.encode(attachments, forKey: .attachments)
        try container.encode(model, forKey: .model)
    }
}
