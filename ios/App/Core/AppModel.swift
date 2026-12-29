import Foundation

/// Whether the app is paired, and the pairing in progress.
@MainActor
final class AppModel: ObservableObject {
    enum PairingStatus: Equatable {
        case scanning
        case pairing
        case failed(String)
    }

    @Published private(set) var isPaired: Bool
    @Published private(set) var pairingStatus: PairingStatus = .scanning
    /// The name `t3-voice devices list` shows for this iPhone. iOS gives apps only the model
    /// name ("iPhone"), so the user can type a better one before scanning.
    @Published var deviceName: String
    /// Changes on each retry: the screen then restarts the camera, which reports a QR code
    /// only when it first sees it.
    @Published private(set) var scanAttempt = 0

    private let store: ConnectionStore
    private let client: CompanionClient
    /// The name iOS gives the device ("iPhone"), used when the field is left empty.
    private let modelName: String
    /// Ends the voice conversation, if one runs.
    private let endSession: @MainActor () async -> Void

    init(
        store: ConnectionStore,
        transport: HTTPTransport,
        modelName: String,
        endSession: @escaping @MainActor () async -> Void = {}
    ) {
        self.store = store
        client = CompanionClient(transport: transport, store: store)
        self.modelName = modelName
        self.endSession = endSession
        deviceName = modelName
        isPaired = client.isPaired
    }

    /// Called with the text of each QR code the camera reads.
    func scanned(_ text: String) async {
        guard pairingStatus == .scanning else { return }
        guard let qrCode = PairingQRCode(text) else {
            pairingStatus = .failed("Ce QR code n'est pas un code d'appairage T3 Voice.")
            return
        }
        pairingStatus = .pairing
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch try await client.pair(with: qrCode, deviceName: name.isEmpty ? modelName : name) {
            case .paired:
                pairingStatus = .scanning
                isPaired = true
            case .refused:
                pairingStatus = .failed("Code refusé : il a déjà servi ou a expiré. Relance « t3-voice pair ».")
            case let .limited(seconds):
                pairingStatus = .failed("Trop d'essais. Réessaie dans \(waitingTime(seconds)).")
            }
        } catch {
            pairingStatus = .failed("Le companion ne répond pas. Vérifie son adresse et ta connexion.")
        }
    }

    /// Deletes the connection on this iPhone only (kept by Thomas in PR #33). To revoke the
    /// device on the server, run `t3-voice devices revoke` there. A running voice conversation
    /// ends too.
    func forget() async {
        await endSession()
        try? store.delete()
        isPaired = false
        pairingStatus = .scanning
    }

    func retryScanning() {
        pairingStatus = .scanning
        scanAttempt += 1
    }
}
