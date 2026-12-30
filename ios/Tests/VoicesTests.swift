// The voices of the ChatGPT account: listening to one, and choosing one.

import XCTest
@testable import T3Voice

@MainActor
final class VoicesTests: XCTestCase {
    private var transport: FakeTransport!
    private var player: FakeSamplePlayer!
    private var voices: Voices!

    override func setUp() async throws {
        transport = FakeTransport()
        player = FakeSamplePlayer()
        let connection = CompanionConnection(companionURL: URL(string: "https://voice.example.com")!, token: "device-token-1")
        voices = Voices(client: CompanionClient(transport: transport, store: InMemoryConnectionStore(connection)), player: player)
        transport.responses = [response(200, json: """
        {"selected": "flint", "voices": [
          {"id": "flint", "name": "Flint", "description": "British English male", "accent": "English (United Kingdom)", "sampleUrl": "https://example.com/flint.m4a"},
          {"id": "aube", "name": "Aube", "description": "French female", "accent": "French", "sampleUrl": "https://example.com/aube.m4a"},
          {"id": "cove", "name": "Cove", "description": "Composed and direct", "accent": "Martian", "sampleUrl": null}
        ]}
        """)]
        await voices.load()
    }

    private func voice(_ id: String) -> AccountVoice { voices.list!.voices.first { $0.id == id }! }

    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    func testEachVoiceIsDescribedInFrench() {
        XCTAssertEqual(voices.list?.voices.map(\.detail), ["Voix d'homme, accent britannique", "Voix de femme", "Martian"])
        XCTAssertEqual(voices.selected?.name, "Flint")
    }

    func testListeningToAVoiceDoesNotChooseIt() async {
        voices.listen(to: voice("aube"))
        await settle()

        XCTAssertEqual(voices.playing, "aube")
        XCTAssertEqual(voices.selected?.name, "Flint")
        XCTAssertEqual(transport.requests.count, 1)

        player.hasEnded = true
        await settle()
        XCTAssertNil(voices.playing)
        XCTAssertEqual(voices.tried, "aube")
    }

    func testAnotherVoiceReplacesTheOneThatPlays() async {
        voices.listen(to: voice("aube"))
        await settle()
        voices.listen(to: voice("flint"))
        await settle()

        XCTAssertEqual(voices.playing, "flint")
        XCTAssertEqual(player.stopped, ["aube.m4a"])

        voices.listen(to: voice("flint"))
        XCTAssertNil(voices.playing)
    }

    func testTheChosenVoiceIsTheOneOfTheAccount() async throws {
        transport.responses = [response(204)]
        await voices.choose(voice("aube"))

        XCTAssertEqual(voices.selected?.name, "Aube")
        XCTAssertFalse(voices.hasFailed)
        XCTAssertEqual(transport.requests.last?.url?.path, "/voices/selected")
        XCTAssertEqual(transport.jsonBody(of: try XCTUnwrap(transport.requests.last)), ["id": "aube"])
    }

    func testAVoiceTheAccountRefusedIsNotChosen() async {
        transport.responses = [response(503, json: #"{"error":"voices_unavailable"}"#)]
        await voices.choose(voice("aube"))

        XCTAssertEqual(voices.selected?.name, "Flint")
        XCTAssertTrue(voices.hasFailed)

        voices.listen(to: voice("cove"))
        XCTAssertFalse(voices.hasFailed)
    }
}

@MainActor
private final class FakeSamplePlayer: SamplePlayer {
    let level: Float = 0
    var hasEnded = false
    private(set) var stopped: [String] = []

    func play(_ sample: URL) async {
        while !hasEnded, !Task.isCancelled { await Task.yield() }
        if Task.isCancelled { stopped.append(sample.lastPathComponent) }
    }
}
