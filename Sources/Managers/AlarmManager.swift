import Foundation
import Observation
import UIKit

/// Every user setting, saved as one JSON value in UserDefaults.
/// (`@AppStorage` only works inside SwiftUI views, so the `@Observable` manager persists
/// through UserDefaults directly.)
struct AlarmSettings: Codable, Equatable {
    var hour = 6
    var minute = 30
    var isEnabled = true
    var chimeEnabled = true
    var snoozeMinutes = 9

    var startBrightness = 0.0
    var maxBrightness = 1.0
    var rampDuration: TimeInterval = 10 * 60
    var curve: RampCurve = .easeInExponential
    /// Fade the canvas in from black before raising the backlight (gentler at 0% brightness).
    var fadeFromBlack = true

    /// Red level of the night clock: 0.4 ≈ #660000.
    var clockDimness = 0.4

    static let clockDimnessRange: ClosedRange<Double> = 0.1...1.0
    static let snoozeRampDuration: TimeInterval = 10

    var rampConfiguration: RampConfiguration {
        RampConfiguration(
            startBrightness: startBrightness,
            maxBrightness: maxBrightness,
            duration: rampDuration,
            curve: curve,
            canvasLeadIn: fadeFromBlack ? 0.2 : 0
        )
    }
}

/// Owns the alarm schedule, the screen state (night clock vs. wake-up light), the brightness
/// ramp and the chime. The views, the app lifecycle and the App Intent all talk to `shared`.
@MainActor
@Observable
final class AlarmManager {
    static let shared = AlarmManager()

    enum Phase: Equatable { case nightClock, wakeLight }
    enum TriggerSource: Equatable { case alarm, snooze, shortcut, test }

    private enum Keys {
        static let settings = "AlarmManager.settings"
        static let armedFireDate = "AlarmManager.armedFireDate"
        static let isSnoozed = "AlarmManager.isSnoozed"
    }

    // MARK: State

    var settings: AlarmSettings {
        didSet { settingsDidChange(from: oldValue) }
    }

    private(set) var phase: Phase = .nightClock
    private(set) var activeSource: TriggerSource?
    /// When the light will next start (the alarm time, or the end of a snooze).
    private(set) var armedFireDate: Date?
    private(set) var isSnoozed = false

    let ramp: BrightnessRampManager
    let chime: ChimePlayer

    var canSnooze: Bool { activeSource != nil && activeSource != .test }
    var isTestRunning: Bool { activeSource == .test }

    /// If the app was closed at alarm time, it still turns the light on if it's reopened
    /// within this window. Later than that, the alarm counts as missed.
    var graceWindow: TimeInterval { settings.rampDuration + 30 * 60 }

    private let notifications: AlarmNotificationScheduler
    private let defaults: UserDefaults
    private let now: () -> Date
    @ObservationIgnored private var activeConfiguration: RampConfiguration?
    @ObservationIgnored private var triggerStartedAt: Date?
    @ObservationIgnored private var schedulerTimer: Timer?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now

        if let data = defaults.data(forKey: Keys.settings),
           let saved = try? JSONDecoder().decode(AlarmSettings.self, from: data) {
            settings = saved
        } else {
            settings = AlarmSettings() // first launch, or saved data from an older format
        }
        armedFireDate = defaults.object(forKey: Keys.armedFireDate) as? Date
        isSnoozed = defaults.bool(forKey: Keys.isSnoozed)

        ramp = BrightnessRampManager(defaults: defaults)
        chime = ChimePlayer()
        notifications = AlarmNotificationScheduler()

        ramp.onReachedTarget = { [weak self] _ in self?.rampReachedTarget() }
        ramp.onPreviewEnded = { [weak self] in self?.testRampEnded() }

        if settings.isEnabled && armedFireDate == nil { rearm() }
        startScheduler()
    }

    // MARK: User actions

    /// Tap anywhere or press Dismiss: stop the sound, restore brightness, back to the night clock.
    func dismiss() {
        let source = activeSource
        chime.stop()
        ramp.stop(restoreBrightness: true)
        returnToNightClock()
        if source == .alarm || source == .snooze {
            rearm() // next occurrence: tomorrow
        }
    }

    /// Same as dismiss, but the light comes back after the snooze time.
    func snooze() {
        chime.stop()
        ramp.stop(restoreBrightness: true)
        returnToNightClock()
        isSnoozed = true
        armedFireDate = now().addingTimeInterval(TimeInterval(settings.snoozeMinutes * 60))
        saveArmState()
        rescheduleFallbackNotifications()
    }

    /// Runs the configured brightness range and white fill as a 10-second preview.
    func startTestRamp() {
        guard phase == .nightClock else { return }
        trigger(.test, configuration: settings.rampConfiguration, startedAt: now())
    }

    /// Called by the Shortcuts intent, typically from a "When Alarm Goes Off" automation.
    /// Visual only, because the Clock alarm is already making sound.
    func startFromShortcut(duration: TimeInterval?, maxBrightness: Double?) {
        let base = settings
        let configuration = RampConfiguration(
            startBrightness: base.startBrightness,
            maxBrightness: maxBrightness ?? base.maxBrightness,
            duration: duration ?? base.rampDuration,
            curve: base.curve,
            canvasLeadIn: base.fadeFromBlack ? 0.2 : 0
        )
        if phase == .wakeLight {
            chime.stop()
            ramp.stop(restoreBrightness: false) // keep the saved brightness for the final restore
        }
        trigger(.shortcut, configuration: configuration, startedAt: now())
    }

    // MARK: App lifecycle

    func sceneDidBecomeActive() {
        UIApplication.shared.isIdleTimerDisabled = true // keep the night clock on while docked
        notifications.requestAuthorizationIfNeeded()

        if phase == .wakeLight {
            if activeSource == .test {
                returnToNightClock()
                ramp.restorePendingBrightnessIfNeeded()
            } else if ramp.phase == .idle,
                      let configuration = activeConfiguration,
                      let startedAt = triggerStartedAt {
                // We were backgrounded mid-wake-up: carry on from where the ramp should be now.
                ramp.start(configuration, alreadyElapsed: now().timeIntervalSince(startedAt))
            }
        } else {
            ramp.restorePendingBrightnessIfNeeded()
        }
        checkSchedule()
    }

    func sceneDidEnterBackground() {
        UIApplication.shared.isIdleTimerDisabled = false
        ramp.suspendForBackground() // the chime keeps playing (audio background mode)
    }

    // MARK: Scheduling

    /// Checked every second while the app runs, and on every return to the foreground.
    func checkSchedule() {
        guard phase == .nightClock, let fireDate = armedFireDate else { return }
        let current = now()
        guard current >= fireDate else { return }

        if current.timeIntervalSince(fireDate) > graceWindow {
            rearm() // missed, e.g. the app was closed all night
            return
        }
        let source: TriggerSource = isSnoozed ? .snooze : .alarm
        let configuration = isSnoozed ? snoozeConfiguration : settings.rampConfiguration
        trigger(source, configuration: configuration, startedAt: fireDate)
    }

    nonisolated static func nextOccurrence(hour: Int, minute: Int, after date: Date,
                                           calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: date,
                          matching: DateComponents(hour: hour, minute: minute, second: 0),
                          matchingPolicy: .nextTime)
    }

    // MARK: Private

    private var snoozeConfiguration: RampConfiguration {
        var configuration = settings.rampConfiguration
        configuration.duration = AlarmSettings.snoozeRampDuration
        configuration.canvasLeadIn = 0
        return configuration
    }

    private func trigger(_ source: TriggerSource, configuration: RampConfiguration, startedAt: Date) {
        activeSource = source
        activeConfiguration = configuration
        triggerStartedAt = startedAt
        phase = .wakeLight
        chime.stop()

        if source == .test {
            ramp.startTestRamp(configuration)
        } else {
            ramp.start(configuration, alreadyElapsed: max(0, now().timeIntervalSince(startedAt)))
        }
    }

    private func rampReachedTarget() {
        guard phase == .wakeLight,
              activeSource == .alarm || activeSource == .snooze,
              settings.chimeEnabled else { return }
        chime.play(fadeIn: 30)
    }

    private func testRampEnded() {
        guard activeSource == .test else { return }
        returnToNightClock()
    }

    private func returnToNightClock() {
        phase = .nightClock
        activeSource = nil
        activeConfiguration = nil
        triggerStartedAt = nil
    }

    private func rearm() {
        isSnoozed = false
        armedFireDate = settings.isEnabled
            ? Self.nextOccurrence(hour: settings.hour, minute: settings.minute, after: now())
            : nil
        saveArmState()
        rescheduleFallbackNotifications()
    }

    private func settingsDidChange(from old: AlarmSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Keys.settings)
        }
        if old.hour != settings.hour || old.minute != settings.minute || old.isEnabled != settings.isEnabled {
            rearm()
        } else if old.rampDuration != settings.rampDuration {
            rescheduleFallbackNotifications()
        }
    }

    private func saveArmState() {
        defaults.set(armedFireDate, forKey: Keys.armedFireDate)
        defaults.set(isSnoozed, forKey: Keys.isSnoozed)
    }

    /// Backup notifications ring when the chime would: alarm time + ramp duration.
    private func rescheduleFallbackNotifications() {
        guard let fireDate = armedFireDate else {
            notifications.cancelAll()
            return
        }
        let rampLength = isSnoozed ? AlarmSettings.snoozeRampDuration : settings.rampDuration
        notifications.schedule(at: fireDate.addingTimeInterval(rampLength), soundFileName: ChimePlayer.fileName)
    }

    private func startScheduler() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkSchedule() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        schedulerTimer = timer
    }
}
