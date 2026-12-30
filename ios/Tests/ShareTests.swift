// What the share sheet sends to the companion.

import XCTest
@testable import T3Voice

@MainActor
final class ShareTests: XCTestCase {
    private let transport = FakeTransport()
    private lazy var client = CompanionClient(
        transport: transport,
        store: InMemoryConnectionStore(CompanionConnection(companionURL: URL(string: "https://voice.example.com")!, token: "t"))
    )
    private let site = ModelCatalog.Project(id: "p1", title: "Site", defaultModel: nil)
    private let app = ModelCatalog.Project(id: "p2", title: "App", defaultModel: nil)

    private func bodies() throws -> [NSDictionary] {
        try transport.requests.map { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? NSDictionary) }
    }

    func testAPageGoesAfterTheWordOfTheUser() async throws {
        let share = Share(client: client, newThreadModel: nil)
        share.choose(site)
        share.text = " Refais ça chez nous "
        share.link = Share.Link(title: "Une page", url: URL(string: "https://example.com/a")!)
        transport.responses = [response(201)]

        let hasLeft = await share.send()

        XCTAssertTrue(hasLeft)
        XCTAssertEqual(transport.requests.first?.url?.path, "/threads")
        XCTAssertEqual(try bodies().first?["text"] as? String, "Refais ça chez nous\n\nUne page\nhttps://example.com/a")
        XCTAssertEqual(try bodies().first?["projectId"] as? String, "p1")
    }

    func testASecondTryHasTheSameIdUntilTheUserChangesSomething() async throws {
        // The first one can have arrived without its answer: T3 takes an id once.
        let share = Share(client: client, newThreadModel: nil)
        share.choose(site)
        share.text = "Regarde"

        _ = await share.send()
        _ = await share.send()
        share.choose(app)
        _ = await share.send()

        let ids = try bodies().map { $0["commandId"] as? String }
        XCTAssertEqual(ids[0], ids[1])
        XCTAssertNotEqual(ids[1], ids[2])
        XCTAssertNotNil(share.problem)
    }
}
