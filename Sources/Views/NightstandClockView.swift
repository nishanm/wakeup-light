import SwiftUI

/// The overnight screen: pure black (#000000), so OLED pixels are off, with a large dim red clock.
/// Swipe up or double-tap opens Settings.
struct NightstandClockView: View {
    @Environment(AlarmManager.self) private var alarm
    @State private var showingSettings = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let red = Color(red: alarm.settings.clockDimness, green: 0, blue: 0)
            ZStack {
                Color.black.ignoresSafeArea()

                ClockFace(date: context.date, color: red)
                    .padding(.horizontal, 40)
                    .offset(Self.burnInOffset(for: context.date))

                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        Image(systemName: "chevron.compact.up")
                            .font(.title2)
                            .foregroundStyle(red.opacity(0.35))
                            .accessibilityHidden(true)
                        Spacer()
                        nextAlarmLabel
                            .foregroundStyle(red.opacity(0.85))
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.height < -60 { showingSettings = true }
            }
        )
        .onTapGesture(count: 2) { showingSettings = true }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .preferredColorScheme(.dark)
                .presentationBackground(.black)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Open Settings") { showingSettings = true }
    }

    @ViewBuilder
    private var nextAlarmLabel: some View {
        Group {
            if let fireDate = alarm.armedFireDate {
                let time = fireDate.formatted(date: .omitted, time: .shortened)
                Label(alarm.isSnoozed ? "Snoozed · \(time)" : time,
                      systemImage: alarm.isSnoozed ? "zzz" : "alarm")
            } else {
                Label("Alarm off", systemImage: "alarm")
                    .opacity(0.6)
            }
        }
        .font(.system(size: 18, weight: .medium, design: .rounded))
    }

    /// Moves the clock a few points each minute, so the same OLED pixels aren't lit all night.
    static func burnInOffset(for date: Date) -> CGSize {
        let minute = Calendar.current.component(.minute, from: date)
        let steps: [CGFloat] = [-8, -4, 0, 4, 8]
        return CGSize(width: steps[minute % 5], height: steps[(minute / 5) % 5])
    }
}

/// Large digital time in the style of StandBy, with AM/PM shown small in 12-hour locales.
private struct ClockFace: View {
    let date: Date
    let color: Color

    private static let uses12HourClock: Bool =
        DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") ?? false

    private static let amPMFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "a"
        return formatter
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(date, format: .dateTime
                .hour(Self.uses12HourClock ? .defaultDigits(amPM: .omitted) : .twoDigits(amPM: .omitted))
                .minute(.twoDigits))
                .font(.system(size: 240, weight: .light, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.2)

            if Self.uses12HourClock {
                Text(Self.amPMFormatter.string(from: date))
                    .font(.system(size: 36, weight: .medium, design: .rounded))
            }
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
    }
}
