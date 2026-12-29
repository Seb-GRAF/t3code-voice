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

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { try? await Services.client.savePushAddress(token: token, topic: Bundle.main.bundleIdentifier!) }
    }

    /// Also while the app is on screen: iOS shows nothing then by default.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
