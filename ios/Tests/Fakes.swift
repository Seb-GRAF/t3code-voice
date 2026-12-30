// In-memory stand-ins for the network and the Keychain, to test the app's logic without them.

import Foundation
@testable import T3Voice

/// Answers each request with the next queued response, and records what was sent.
final class FakeTransport: HTTPTransport {
    private(set) var requests: [URLRequest] = []
    var responses: [HTTPResponse] = []
    /// The answers to the photos, which leave while other requests do.
    var uploads: [HTTPResponse] = []
    /// The lines of the next streams, one array for each. A stream stays open after its last line.
    var streams: [[String]] = []
    /// Runs while a request waits for its answer, like the user acting during a slow network.
    var whileWaiting: (() async -> Void)?

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        await whileWaiting?()
        guard !responses.isEmpty else { throw URLError(.cannotConnectToHost) }
        return responses.removeFirst()
    }

    func upload(_ body: Data, with request: URLRequest, onProgress: @escaping (Double) -> Void) async throws -> HTTPResponse {
        guard !uploads.isEmpty else { throw URLError(.notConnectedToInternet) }
        onProgress(1)
        return uploads.removeFirst()
    }

    func stream(_ request: URLRequest) async throws -> HTTPStream {
        requests.append(request)
        guard !streams.isEmpty else { throw URLError(.cannotConnectToHost) }
        let lines = streams.removeFirst()
        return HTTPStream(status: 200, headers: [:], lines: AsyncThrowingStream { continuation in
            lines.forEach { continuation.yield($0) }
        })
    }

    /// The JSON body of a request, decoded as a dictionary.
    func jsonBody(of request: URLRequest) -> [String: String]? {
        guard let data = request.httpBody else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }
}

final class InMemoryConnectionStore: ConnectionStore {
    var connection: CompanionConnection?

    init(_ connection: CompanionConnection? = nil) {
        self.connection = connection
    }

    func load() throws -> CompanionConnection? { connection }
    func save(_ connection: CompanionConnection) throws { self.connection = connection }
    func delete() throws { connection = nil }
}

func response(_ status: Int, json: String = "", headers: [String: String] = [:]) -> HTTPResponse {
    HTTPResponse(status: status, headers: headers, body: Data(json.utf8))
}

/// Face ID that answers what the test says.
final class FakeAuthenticator: Authenticator {
    var allows = true
    private(set) var askCount = 0

    func authenticate(to reason: String) async -> Bool {
        askCount += 1
        return allows
    }
}

/// Settings that nobody changed yet, kept away from those of the app.
@MainActor
func newSettings() -> AppSettings {
    let defaults = UserDefaults(suiteName: "T3VoiceTests")!
    defaults.removePersistentDomain(forName: "T3VoiceTests")
    return AppSettings(defaults: defaults)
}

/// A WebRTC call without WebRTC: it gives a fixed offer and lets the test send its events.
@MainActor
final class FakeVoiceCall: VoiceCall {
    var offer = "v=0 offer"
    var startError: Error?
    var acceptError: Error?
    var speakerError: Error?
    var hasHeadset = false
    private(set) var speakerOn = false
    private(set) var acceptedAnswer: String?
    private(set) var reconnections = 0
    private(set) var hungUp = false
    private(set) var isDisconnected = false
    var isOnThePhone = false
    private(set) var muted = false
    private(set) var silenced = false
    var assistantLevel: Float = 0
    private var onEvent: (@MainActor (VoiceCallEvent) async -> Void)?

    func start(onEvent: @escaping @MainActor (VoiceCallEvent) async -> Void) async throws -> String {
        self.onEvent = onEvent
        if let startError { throw startError }
        return offer
    }

    func reconnect() async throws -> String {
        reconnections += 1
        isDisconnected = false
        return "\(offer) \(reconnections)"
    }

    /// The phone call then takes the voice off the speaker, and nothing reports it.
    func disconnect() {
        isDisconnected = true
        speakerOn = false
    }

    func takeAudioBack() async -> Bool { !isOnThePhone }

    func accept(answer: String) async throws {
        if let acceptError { throw acceptError }
        acceptedAnswer = answer
    }

    func hangUp() {
        hungUp = true
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
    }

    func setSilenced(_ silenced: Bool) {
        self.silenced = silenced
    }

    /// What the data channel or the peer connection reports.
    func emit(_ event: VoiceCallEvent) async {
        await onEvent?(event)
    }

    func setSpeaker(_ on: Bool) throws {
        if let speakerError { throw speakerError }
        speakerOn = on
    }

    var output: AudioOutput { speakerOn ? .speaker : hasHeadset ? .airPods : .iPhone }

    func levels() -> VoiceLevels { VoiceLevels(assistant: assistantLevel) }

    /// iOS moves the voice off the speaker, as when AirPods connect, and reports the new route.
    func leaveSpeaker() async {
        speakerOn = false
        await emit(.routeChanged)
    }
}

/// Records every state the user was shown, and every sound they heard.
@MainActor
final class FakeFeedback: SessionFeedback {
    /// Each time the speaker was shown on or off.
    private(set) var speakerShown: [Bool] = []
    private(set) var shown: [SessionState] = []
    private(set) var sounds: [SessionSound] = []
    private(set) var actingSoundPlays = false
    private(set) var activityEnd: Date?

    func show(_ state: SessionState) {
        shown.append(state)
    }

    func endActivity(at date: Date) {
        activityEnd = date
    }

    func showSpeaker(_ on: Bool) {
        speakerShown.append(on)
    }

    func play(_ sound: SessionSound) {
        sounds.append(sound)
    }

    func playActingSound() {
        actingSoundPlays = true
    }

    func stopActingSound() {
        actingSoundPlays = false
    }
}
