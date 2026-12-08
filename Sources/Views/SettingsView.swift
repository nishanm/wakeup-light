import SwiftUI

/// Dark settings sheet, so opening it at night isn't blinding.
struct SettingsView: View {
    @Environment(AlarmManager.self) private var alarm
    @Environment(\.dismiss) private var dismissSheet

    private static let durationPresets: [(label: String, seconds: TimeInterval)] = [
        ("10 sec", 10), ("30 sec", 30), ("60 sec", 60),
        ("5 min", 300), ("10 min", 600), ("15 min", 900), ("20 min", 1200), ("30 min", 1800),
    ]

    var body: some View {
        @Bindable var alarm = alarm

        NavigationStack {
            Form {
                Section("Alarm") {
                    Toggle("Alarm on", isOn: $alarm.settings.isEnabled)
                    DatePicker("Light starts at", selection: alarmTime, displayedComponents: .hourAndMinute)
                        .disabled(!alarm.settings.isEnabled)
                    Stepper("Snooze: \(alarm.settings.snoozeMinutes) min",
                            value: $alarm.settings.snoozeMinutes, in: 1...30)
                    Toggle("Gentle chime when the light is full", isOn: $alarm.settings.chimeEnabled)
                    if alarm.settings.chimeEnabled {
                        Button("Play chime") { alarm.chime.preview() }
                    }
                }

                Section {
                    PercentSlider(title: "Start brightness", value: $alarm.settings.startBrightness,
                                  range: RampConfiguration.startBrightnessRange)
                    PercentSlider(title: "Target brightness", value: $alarm.settings.maxBrightness,
                                  range: RampConfiguration.maxBrightnessRange)
                    Picker("Ramp duration", selection: $alarm.settings.rampDuration) {
                        ForEach(Self.durationPresets, id: \.seconds) { preset in
                            Text(preset.label).tag(preset.seconds)
                        }
                    }
                    Picker("Curve", selection: $alarm.settings.curve) {
                        ForEach(RampCurve.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Fade in from black first", isOn: $alarm.settings.fadeFromBlack)
                    Button {
                        dismissSheet()
                        Task {
                            try? await Task.sleep(for: .milliseconds(450)) // let the sheet close first
                            alarm.startTestRamp()
                        }
                    } label: {
                        Label("Test Ramp (10-second preview)", systemImage: "sun.max")
                    }
                } header: {
                    Text("Wake-up light")
                } footer: {
                    Text("Ease-In starts slowly and speeds up, which looks more like a real sunrise.")
                }

                Section("Night clock") {
                    PercentSlider(title: "Clock brightness", value: $alarm.settings.clockDimness,
                                  range: AlarmSettings.clockDimnessRange)
                }

                Section("Tips") {
                    Tip(icon: "bolt.fill", text: "Open automatically when you plug in: in Shortcuts, go to Automation → + → Charger → Is Connected → Run Immediately → Next → New Blank Automation → Open App → Wake-Up Light. Plug in while the phone is unlocked and this clock comes straight up.")
                    Tip(icon: "powerplug", text: "Leave this app open on the charger overnight. If you lock the phone, iOS shows StandBy instead and the light can't turn on. A backup notification will still ring.")
                    Tip(icon: "lock.iphone", text: "Optional: turn on Guided Access (Settings → Accessibility) to lock the phone to this app.")
                    Tip(icon: "alarm", text: "To use the Clock app's alarm instead: in Shortcuts, add an Automation → Alarm → \"Is Stopped\" or \"Goes Off\" → Start Wake-Up Screen Ramp, set to Run Immediately. It works best with this app already open.")
                }
            }
            .navigationTitle("Wake-Up Light")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismissSheet() }
                }
            }
        }
    }

    /// Maps the stored hour and minute to the DatePicker and back, saving both in one write.
    private var alarmTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: alarm.settings.hour,
                                      minute: alarm.settings.minute,
                                      second: 0, of: Date()) ?? Date()
            },
            set: { newValue in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                var settings = alarm.settings
                settings.hour = parts.hour ?? settings.hour
                settings.minute = parts.minute ?? settings.minute
                alarm.settings = settings
            }
        )
    }
}

private struct PercentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: 0.01)
        }
    }
}

private struct Tip: View {
    let icon: String
    let text: String

    var body: some View {
        Label {
            Text(text).font(.footnote).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: icon)
        }
    }
}
