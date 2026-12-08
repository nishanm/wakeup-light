import Foundation
import UserNotifications

/// Backup for nights when the app isn't in the foreground at wake time (crash, or the phone
/// was locked). It schedules a few chime notifications, a minute apart, for the moment the
/// chime would ring.
///
/// While the app is open, the app delegate hides these (`willPresent` → []) because the app
/// is already handling the alarm. Dismiss or snooze cancels them and schedules the next set.
///
/// Limits: notification sounds play for at most 30 s and follow Silent mode and Focus. On
/// iOS 26+, AlarmKit would be a stronger backup.
@MainActor
final class AlarmNotificationScheduler {
    static let identifierPrefix = "wakeuplight.fallback."
    static let repeatCount = 3
    static let repeatSpacing: TimeInterval = 60

    private let center = UNUserNotificationCenter.current()
    private var identifiers: [String] {
        (0..<Self.repeatCount).map { Self.identifierPrefix + String($0) }
    }

    /// Asks once. iOS doesn't show the prompt again after the user has answered.
    func requestAuthorizationIfNeeded() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func schedule(at date: Date, soundFileName: String) {
        cancelAll()
        guard date > Date() else { return }

        for index in 0..<Self.repeatCount {
            let content = UNMutableNotificationContent()
            content.title = "Good morning"
            content.body = index == 0
                ? "Time to wake up. Open Wake-Up Light to turn on your light."
                : "Still time to get up."
            content.sound = UNNotificationSound(named: UNNotificationSoundName(soundFileName))
            content.interruptionLevel = .active

            let fireDate = date.addingTimeInterval(Double(index) * Self.repeatSpacing)
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second], from: fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: identifiers[index], content: content, trigger: trigger)
            center.add(request, withCompletionHandler: nil)
        }
    }

    func cancelAll() {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}
