import UIKit
import UserNotifications

/// The notifications the companion sends outside a conversation. iOS gives the address Apple
/// reaches this iPhone at, and it can change: the companion gets it at each launch.
final class PushNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static func start() async {
        guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
        else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    static var areRefused: Bool {
        get async { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied }
    }

    static func stop() {
        UIApplication.shared.unregisterForRemoteNotifications()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// A link that starts the app comes here before the app is active, and to SwiftUI after.
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let link = options.urlContexts.first.flatMap({ ThreadLink($0.url) }) { Services.threads.open(link) }
        return UISceneConfiguration(name: nil, sessionRole: session.role)
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { try? await Services.client.savePushAddress(token: token, topic: Bundle.main.bundleIdentifier!) }
    }

    /// Also while the app is on screen: iOS shows nothing then by default. The thread that the user
    /// already looks at says it itself.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if let shown = Services.threads.shown, shown == notification.threadId { return [] }
        return [.banner, .sound]
    }

    /// The user touched it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        Services.threads.open(ThreadLink(id: response.notification.threadId))
    }
}

private extension UNNotification {
    var threadId: String? { request.content.userInfo["threadId"] as? String }
}
