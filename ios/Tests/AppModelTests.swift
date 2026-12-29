// Pairing and forgetting the companion, through the app model with a fake network and a fake Keychain.

import XCTest
@testable import T3Voice

@MainActor
final class AppModelTests: XCTestCase {
    private let qrCode = "t3voice://pair?url=https%3A%2F%2Fvoice.example.com&code=one-time-code"
    private let paired = CompanionConnection(
        companionURL: URL(string: "https://voice.example.com")!,
        token: "device-token-1"
    )

    // MARK: Pairing

    func testScanningAValidCodePairsWithTheNameTheUserTyped() async {
        let transport = FakeTransport()
        transport.responses = [response(200, json: #"{"token":"device-token-1","device":{"id":"d1","name":"iPhone de Thomas"}}"#)]
        let model = AppModel(store: InMemoryConnectionStore(), transport: transport, modelName: "iPhone")
        model.deviceName = "  iPhone de Thomas "

        await model.scanned(qrCode)

        XCTAssertTrue(model.isPaired)
        XCTAssertEqual(model.pairingStatus, .scanning)
        XCTAssertEqual(transport.jsonBody(of: transport.requests[0])?["name"], "iPhone de Thomas")
    }

    func testAnEmptyNameFallsBackToTheModelName() async {
        let transport = FakeTransport()
        transport.responses = [response(200, json: #"{"token":"t","device":{"id":"d1","name":"iPhone"}}"#)]
        let model = AppModel(store: InMemoryConnectionStore(), transport: transport, modelName: "iPhone")
        model.deviceName = "   "

        await model.scanned(qrCode)

        XCTAssertEqual(transport.jsonBody(of: transport.requests[0])?["name"], "iPhone")
    }

    func testAnotherQRCodeSendsNothingAndSaysWhy() async {
        let transport = FakeTransport()
        let model = AppModel(store: InMemoryConnectionStore(), transport: transport, modelName: "iPhone")

        await model.scanned("https://example.com")

        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(model.pairingStatus, .failed("Ce QR code n'est pas un code d'appairage T3 Voice."))
    }

    func testARefusedCodeAsksToRunPairAgain() async {
        let transport = FakeTransport()
        transport.responses = [response(401)]
        let model = AppModel(store: InMemoryConnectionStore(), transport: transport, modelName: "iPhone")

        await model.scanned(qrCode)

        XCTAssertFalse(model.isPaired)
        XCTAssertEqual(model.pairingStatus, .failed("Code refusé : il a déjà servi ou a expiré. Relance « t3-voice pair »."))
    }

    func testTooManyCodesGivesTheWaitInWholeMinutes() async {
        let transport = FakeTransport()
        transport.responses = [response(429, headers: ["retry-after": "421"]), response(429)]
        let model = AppModel(store: InMemoryConnectionStore(), transport: transport, modelName: "iPhone")

        await model.scanned(qrCode)
        XCTAssertEqual(model.pairingStatus, .failed("Trop d'essais. Réessaie dans 8 minutes."))

        model.retryScanning()
        await model.scanned(qrCode)
        XCTAssertEqual(model.pairingStatus, .failed("Trop d'essais. Réessaie dans quelques minutes."))
    }

    func testRetryingRestartsTheScanner() {
        let model = AppModel(store: InMemoryConnectionStore(), transport: FakeTransport(), modelName: "iPhone")
        let before = model.scanAttempt

        model.retryScanning()

        XCTAssertNotEqual(model.scanAttempt, before)
    }

    func testForgettingEndsTheVoiceSession() async {
        // Without it, the microphone and the Live Activity would stay on after "Oublier".
        let store = InMemoryConnectionStore(paired)
        var ended = false
        let model = AppModel(store: store, transport: FakeTransport(), modelName: "iPhone", endSession: { ended = true })

        await model.forget()

        XCTAssertTrue(ended)
        XCTAssertNil(store.connection)
        XCTAssertFalse(model.isPaired)
    }
}
