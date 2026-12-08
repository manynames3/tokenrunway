import SwiftUI
import UserNotifications

/// iPhone and iPad: the same face and list as the watch, plus home-screen
/// and lock-screen widgets.
@main
struct TokenRunwayPhoneApp: App {
    init() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark) }
    }
}
