import SwiftUI
import UserNotifications
import WatchKit

@main
struct TokenRunwayApp: App {
    @WKApplicationDelegateAdaptor var delegate: Delegate

    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// Wakes every 15 minutes in the background (watchOS decides exactly when),
/// fetches, warns, and refreshes the complications.
final class Delegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        schedule()
    }

    func handle(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            guard let refresh = task as? WKApplicationRefreshBackgroundTask else {
                task.setTaskCompletedWithSnapshot(false)
                continue
            }
            Task {
                await Sync.run()
                schedule()
                refresh.setTaskCompletedWithSnapshot(false)
            }
        }
    }

    func schedule() {
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: .now + 15 * 60, userInfo: nil) { _ in }
    }
}
