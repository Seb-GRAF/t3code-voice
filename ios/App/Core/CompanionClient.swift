import Foundation

/// An HTTP answer, with header names in lower case.
struct HTTPResponse {
    let status: Int
    let headers: [String: String]
    let body: Data
}

/// An HTTP answer whose lines come one by one, for as long as the connection is open.
struct HTTPStream {
    let status: Int
    let headers: [String: String]
    let lines: AsyncThrowingStream<String, Error>
}

/// Sends one HTTP request. The real one is URLSession; tests use a fake.
protocol HTTPTransport {
    func send(_ request: URLRequest) async throws -> HTTPResponse
    /// Tells on the way how much of the body has left, from 0 to 1.
    func upload(_ body: Data, with request: URLRequest, onProgress: @escaping (Double) -> Void) async throws -> HTTPResponse
    func stream(_ request: URLRequest) async throws -> HTTPStream
}

enum PairingResult: Equatable {
    case paired(CompanionConnection)
    /// A wrong, used or expired code, or no pairing window open: the companion says no more.
    case refused
    /// Too many wrong codes lately, for every caller: retry after this many seconds.
    case limited(retryAfterSeconds: Int?)
}

enum CompanionError: Error, Equatable {
    /// No connection is stored: the app must pair first.
    case notPaired
    /// The companion refused the token: the device was revoked, or the companion was reset.
    case unauthorized
    /// The companion is reconnecting to T3 and has no fresh state to give.
    case t3Unavailable
    /// The companion has no OpenAI key: voice conversations are off.
    case voiceUnavailable
    /// OpenAI refused the session or could not be reached.
    case voiceEngineFailed
    /// Today's sessions cost the companion's daily budget: no new one until tomorrow.
    case budgetReached
    /// A proxy in front of the companion (the Cloudflare tunnel) answered for it: the
    /// companion is down or out of reach.
    case unreachable
    case limited(retryAfterSeconds: Int?)
    /// The agent's question was already answered, here or in T3.
    case noLongerWaits
    case unexpected(status: Int)
}

/// What the screen says when a request to the companion fails.
func companionMessage(for error: Error) -> String {
    switch error as? CompanionError {
    case .t3Unavailable?: "Le companion se reconnecte à T3. Réessaie dans un instant."
    case let .limited(seconds)?: "Trop de requêtes. Réessaie dans \(waitingTime(seconds))."
    case .noLongerWaits?: "C'est déjà réglé."
    case let .unexpected(status)?: "Le companion a répondu une erreur (\(status))."
    case nil where error is PhotoError: "Cette photo n'a pas pu être lue."
    default: "Le companion ne répond pas."
    }
}

/// The same request can work a little later, when the companion or T3 answers again.
func canWorkLater(_ error: Error) -> Bool {
    error is URLError || error as? CompanionError == .unreachable || error as? CompanionError == .t3Unavailable
}

/// The iPhone itself is not connected. Behind a VPN, only the companion seems away.
func isOffline(_ error: Error) -> Bool {
    [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains((error as? URLError)?.code)
}

func waitingTime(_ seconds: Int?) -> String {
    guard let seconds else { return "quelques minutes" }
    let minutes = max(1, (seconds + 59) / 60)
    return minutes == 1 ? "1 minute" : "\(minutes) minutes"
}

/// The companion's HTTP API, as the app calls it (`companion/README.md`, "Routes").
struct CompanionClient {
    let transport: HTTPTransport
    let store: ConnectionStore

    /// A connection is stored. A failed Keychain read counts as not paired.
    var isPaired: Bool {
        (try? store.load()) != nil
    }

    func pair(with qrCode: PairingQRCode, deviceName: String) async throws -> PairingResult {
        var request = URLRequest(url: qrCode.companionURL.appending(path: "pair"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": qrCode.code, "name": deviceName])
        let response = try await transport.send(request)
        switch response.status {
        case 200:
            let answer = try JSONDecoder().decode(PairAnswer.self, from: response.body)
            let connection = CompanionConnection(companionURL: qrCode.companionURL, token: answer.token)
            try store.save(connection)
            return .paired(connection)
        case 401:
            return .refused
        case 429:
            return .limited(retryAfterSeconds: retryAfter(response))
        default:
            throw CompanionError.unexpected(status: response.status)
        }
    }

    /// Starts a voice conversation: the companion sends the offer to the voice engine and
    /// gives back its answer. It can take up to about 18 seconds.
    func openSession(offer: String, timeZone: String) async throws -> OpenedSession {
        let connection = try storedConnection()
        let body = try JSONEncoder().encode(["sdp": offer, "timeZone": timeZone])
        let response = try await sendWithToken(method: "POST", path: "sessions", body: body, connection: connection)
        switch response.status {
        case 201:
            let answer = try JSONDecoder().decode(SessionAnswer.self, from: response.body)
            return OpenedSession(id: answer.sessionId, answer: answer.sdp, connection: connection)
        case 403:
            throw CompanionError.budgetReached
        case 502 where errorCode(response) == "voice_engine_failed":
            throw CompanionError.voiceEngineFailed
        case 503 where errorCode(response) == "voice_unavailable":
            throw CompanionError.voiceUnavailable
        default:
            throw commonError(response)
        }
    }

    /// Ends the conversation on the companion. A session it no longer has is already ended.
    func closeSession(_ session: OpenedSession) async throws {
        let connection = newestConnection(of: session)
        let response = try await sendWithToken(method: "DELETE", path: "sessions/\(session.id)", connection: connection)
        switch response.status {
        case 204, 404:
            return
        default:
            throw commonError(response)
        }
    }

    /// Tells the companion the call is connected, or the microphone was muted or unmuted. A
    /// session it no longer has has nothing to say or count.
    func send(_ event: SessionEvent, lostSeconds: Int? = nil, in session: OpenedSession) async throws {
        let body = try JSONEncoder().encode(EventBody(type: event.rawValue, lostSeconds: lostSeconds))
        let response = try await sendWithToken(
            method: "POST",
            path: "sessions/\(session.id)/events",
            body: body,
            connection: newestConnection(of: session)
        )
        switch response.status {
        case 204, 404:
            return
        default:
            throw commonError(response)
        }
    }

    /// What the user chose in the settings, for this session.
    func send(_ preferences: CallPreferences, in session: OpenedSession) async throws {
        let response = try await sendWithToken(
            method: "PUT",
            path: "sessions/\(session.id)/preferences",
            body: JSONEncoder().encode(preferences),
            connection: newestConnection(of: session)
        )
        switch response.status {
        case 204, 404:
            return
        default:
            throw commonError(response)
        }
    }

    /// What the user types to the assistant, which answers aloud. False when the session is over.
    func say(_ text: String, in session: OpenedSession) async throws -> Bool {
        let response = try await sendWithToken(
            method: "POST",
            path: "sessions/\(session.id)/text",
            body: JSONEncoder().encode(["text": text]),
            connection: newestConnection(of: session)
        )
        switch response.status {
        case 204: return true
        case 404: return false
        default: throw commonError(response)
        }
    }

    /// Where Apple's push service reaches this iPhone, for the news outside a conversation.
    func savePushAddress(token: String, topic: String) async throws {
        let body = try JSONEncoder().encode(["token": token, "topic": topic])
        let response = try await sendWithToken(
            method: "PUT",
            path: "devices/me/push",
            body: body,
            connection: storedConnection()
        )
        guard response.status == 204 else { throw commonError(response) }
    }

    /// The newest token of the device that opened the session: the companion closes a session
    /// only for that device, and refuses an old token once its replacement was used. The
    /// stored connection is that device's when it holds the session's token or its
    /// replacement. Otherwise it is gone ("Oublier") or another device's (paired again), and
    /// the session's own connection is used.
    private func newestConnection(of session: OpenedSession) -> CompanionConnection {
        guard let stored = try? store.load(),
              stored.companionURL == session.connection.companionURL,
              stored.token == session.connection.token || stored.replacedToken == session.connection.token
        else { return session.connection }
        return stored
    }

    func storedConnection() throws -> CompanionConnection {
        guard let connection = try store.load() else { throw CompanionError.notPaired }
        return connection
    }

    /// Sends a request with the device token, and stores the new token the companion may give.
    func sendWithToken(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        connection: CompanionConnection
    ) async throws -> HTTPResponse {
        var request = request(path, query: query, on: connection)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let response = try await transport.send(request)
        try storeNewToken(response.headers, of: connection)
        return response
    }

    /// A token 30 days old is replaced on use: the old one works until the new one is used.
    /// A connection forgotten or replaced while the request was out is left as it is.
    func storeNewToken(_ headers: [String: String], of connection: CompanionConnection) throws {
        guard let replacement = headers["t3voice-token"], !replacement.isEmpty,
              try store.load() == connection
        else { return }
        var rotated = connection
        rotated.token = replacement
        rotated.replacedToken = connection.token
        try store.save(rotated)
    }

    /// The path is already percent-encoded.
    func request(_ path: String, query: [URLQueryItem] = [], on connection: CompanionConnection) -> URLRequest {
        var url = URLComponents(url: connection.companionURL, resolvingAgainstBaseURL: false)!
        url.percentEncodedPath = (url.percentEncodedPath.hasSuffix("/") ? url.percentEncodedPath : url.percentEncodedPath + "/") + path
        if !query.isEmpty {
            url.queryItems = query
            // A "+" in a query means a space for the companion, and URLComponents leaves it as is.
            url.percentEncodedQuery = url.percentEncodedQuery?.replacing("+", with: "%2B")
        }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The answers every route with a device token can give.
    func commonError(_ response: HTTPResponse) -> CompanionError {
        switch response.status {
        case 401: .unauthorized
        case 409: .noLongerWaits
        case 503 where errorCode(response) == "t3_unavailable": .t3Unavailable
        case 429: .limited(retryAfterSeconds: retryAfter(response))
        // Gateway answers: the tunnel is up but nothing answers behind it (530: the tunnel
        // itself is down). The companion's own 502 and 503 carry an error code, checked above.
        case 502, 503, 504, 530: .unreachable
        default: .unexpected(status: response.status)
        }
    }

    /// The `error` field of the companion's JSON answer. A proxy's answer has none.
    private func errorCode(_ response: HTTPResponse) -> String? {
        (try? JSONDecoder().decode(ErrorAnswer.self, from: response.body))?.error
    }

    private func retryAfter(_ response: HTTPResponse) -> Int? {
        response.headers["retry-after"].flatMap { Int($0) }
    }
}

private struct ErrorAnswer: Decodable {
    let error: String
}

private struct PairAnswer: Decodable {
    let token: String
}

private struct EventBody: Encodable {
    let type: String
    let lostSeconds: Int?
}

private struct SessionAnswer: Decodable {
    let sessionId: String
    let sdp: String
}

/// What the app tells the companion about its session (`POST /sessions/:id/events`).
enum SessionEvent: String {
    /// The phone hears the voice engine: the companion says the first words.
    case connected
    /// The same, in a session that replaces one whose connection dropped.
    case reconnected
    case mute
    case unmute
    /// The user cut the assistant.
    case cut
}

/// A voice conversation the companion opened: its id, the voice engine's SDP answer, and the
/// connection that opened it.
struct OpenedSession: Equatable {
    let id: String
    let answer: String
    let connection: CompanionConnection
}
