import AppIntents

/// "Start Wake-Up Screen Ramp", for Shortcuts. Pair it with a personal automation
/// (Automation → Alarm → "Goes Off") so the native Clock alarm also turns on the light.
///
/// `openAppWhenRun` brings the app to the foreground, which is the only place it can control
/// brightness. If the phone is locked, iOS may ask you to unlock first, so this works best
/// with the app already open on the nightstand.
struct StartWakeUpRampIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Wake-Up Screen Ramp"
    static let description = IntentDescription(
        "Fills the screen with white light and raises the brightness to the target over the chosen time.")
    static let openAppWhenRun = true

    @Parameter(title: "Duration (seconds)", default: 60, inclusiveRange: (5, 1800))
    var durationSeconds: Int

    @Parameter(title: "Target Brightness (%)", default: 100, inclusiveRange: (30, 100))
    var targetBrightnessPercent: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Ramp the screen to \(\.$targetBrightnessPercent)% over \(\.$durationSeconds) seconds")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AlarmManager.shared.startFromShortcut(
            duration: TimeInterval(durationSeconds),
            maxBrightness: Double(targetBrightnessPercent) / 100
        )
        return .result()
    }
}

/// Makes the intent appear in Shortcuts and Siri without any setup.
struct WakeUpLightShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartWakeUpRampIntent(),
            phrases: [
                "Start wake-up light in \(.applicationName)",
                "Start \(.applicationName) ramp",
            ],
            shortTitle: "Wake-Up Ramp",
            systemImageName: "sun.max.fill"
        )
    }
}
