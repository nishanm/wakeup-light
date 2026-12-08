import SwiftUI
import UserNotifications

@main
struct WakeUpLightApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var alarm = AlarmManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(alarm)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                alarm.sceneDidBecomeActive()
            case .background:
                alarm.sceneDidEnterBackground()
            default:
                break // .inactive (Control Center, notification shade): keep everything running
            }
        }
    }
}

/// Switches between the dim night clock and the wake-up light.
struct RootView: View {
    @Environment(AlarmManager.self) private var alarm

    var body: some View {
        ZStack {
            NightstandClockView()
            if alarm.phase == .wakeLight {
                WakeUpLightView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.8), value: alarm.phase)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// The app is open, so it's already handling the alarm: hide the backup notification.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }

    /// The user tapped a backup notification: the app is opening, so check whether the light is due.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            AlarmManager.shared.checkSchedule()
            completionHandler()
        }
    }
}
