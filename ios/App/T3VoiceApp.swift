import SwiftUI
import UIKit

/// The one place that builds the real Keychain, network, WebRTC, Face ID and Live Activity.
/// The Live Activity's End button and the start intent (Action Button, Siri, Control Center)
/// reach the session through here.
@MainActor
enum Services {
    static let store = KeychainConnectionStore()
    static let transport = URLSessionTransport()
    static let client = CompanionClient(transport: transport, store: store)
    static let session = VoiceSessionController(
        client: client,
        authenticator: FaceIDAuthenticator(),
        makeCall: { WebRTCCall() },
        feedback: LiveActivityFeedback(),
        timeZone: TimeZone.current.identifier
    )
}

@main
struct T3VoiceApp: App {
    @UIApplicationDelegateAdaptor private var notifications: PushNotifications
    @StateObject private var model = AppModel(
        store: Services.store,
        transport: Services.transport,
        modelName: UIDevice.current.model,
        endSession: { await Services.session.end() }
    )
    @ObservedObject private var session = Services.session

    var body: some Scene {
        WindowGroup {
            Group {
                if model.isPaired {
                    ActivityView()
                } else {
                    PairingView()
                }
            }
            .environmentObject(model)
            .environmentObject(session)
            .task(id: model.isPaired) {
                if model.isPaired { await PushNotifications.start() } else { PushNotifications.stop() }
            }
        }
    }
}
