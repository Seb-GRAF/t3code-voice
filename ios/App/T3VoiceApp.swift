import SwiftUI
import UIKit

/// The one place that builds the real Keychain, network, WebRTC, Face ID and Live Activity.
/// The Live Activity's End button and the start intent (Action Button, Siri, Control Center)
/// reach the session through here.
@MainActor
enum Services {
    static let store = KeychainStore.connection
    static let transport = URLSessionTransport()
    static let client = CompanionClient(transport: transport, store: store)
    static let authenticator = FaceIDAuthenticator()
    static let settings = AppSettings()
    static let pictures = PictureLoader(client: client)
    static let feedback = LiveActivityFeedback()
    static let session = VoiceSessionController(
        client: client,
        authenticator: authenticator,
        settings: settings,
        makeCall: { WebRTCCall(keepsMusic: settings.keepsMusic, callWord: CallWord(settings.callWord)) },
        feedback: feedback,
        timeZone: TimeZone.current.identifier
    )
    static let voices = Voices(client: client, player: SpeakerSample(isInCall: { session.state != .idle }))
    static let model = AppModel(
        store: store,
        transport: transport,
        modelName: UIDevice.current.model,
        endSession: { await session.end() }
    )
    static let threads = {
        let threads = ThreadStore(
            client: client,
            authenticator: authenticator,
            settings: settings,
            onUnauthorized: { await model.forget() }
        )
        if model.isPaired { threads.takeKept() }
        return threads
    }()
    static let phoneLock = PhoneLock()
    static let lockScreen = LockScreen(
        store: threads,
        session: session,
        settings: settings,
        isUnlocked: { phoneLock.isUnlocked },
        show: { feedback.show($0, isNew: $1) }
    )
}

@main
struct T3VoiceApp: App {
    @UIApplicationDelegateAdaptor private var notifications: PushNotifications
    @StateObject private var model = Services.model
    @State private var isOpen = false
    @Environment(\.scenePhase) private var scenePhase
    private let settings = Services.settings
    private let threads = Services.threads

    var body: some Scene {
        WindowGroup {
            Group {
                if model.isPaired { RootView(store: threads) } else { PairingView() }
            }
            .transition(.opacity)
            .animation(.smooth(duration: 0.6), value: model.isPaired)
            .environmentObject(model)
            .environment(Services.session)
            .environment(threads)
            .environment(settings)
            .environment(Services.voices)
            .environment(\.pictures, Services.pictures)
            .onOpenURL { if let link = ThreadLink($0) { threads.open(link) } }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .background:
                    isOpen = false
                    threads.leave()
                    finishSending()
                // Face ID and the Control Center make the app inactive, then active again.
                case .active where !isOpen:
                    isOpen = true
                    // iOS gives the link, or the notification that was touched, before this.
                    if settings.callsOnOpening, !threads.cameByLink { Task { await Services.session.start() } }
                default: break
                }
            }
            .task { await Services.lockScreen.follow() }
            .task { await threads.keep() }
            .task { await giveModelToShareSheet() }
            .task(id: model.isPaired) {
                if model.isPaired {
                    await PushNotifications.start()
                } else {
                    PushNotifications.stop()
                    Services.pictures.forget()
                    threads.forget()
                }
            }
        }
    }

    private func giveModelToShareSheet() async {
        for await model in Observations({ settings.newThreadModel }) {
            if let model { try? KeychainStore.newThreadModel.save(model) } else { try? KeychainStore.newThreadModel.delete() }
        }
    }

    /// iOS leaves about half a minute to the messages on their way when the user goes elsewhere.
    private func finishSending() {
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask { app.endBackgroundTask(task) }
        Task {
            while threads.isSending { try? await Task.sleep(for: .seconds(0.5)) }
            app.endBackgroundTask(task)
        }
    }
}
