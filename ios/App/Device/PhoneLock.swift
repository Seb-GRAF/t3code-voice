import Observation
import UIKit

/// Whether the iPhone is locked, also while the app is in the background.
@MainActor
@Observable
final class PhoneLock {
    private(set) var isUnlocked = UIApplication.shared.isProtectedDataAvailable

    init() {
        let center = NotificationCenter.default
        for (name, unlocks) in [
            (UIApplication.protectedDataDidBecomeAvailableNotification, true),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, false),
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isUnlocked = unlocks }
            }
        }
    }
}
