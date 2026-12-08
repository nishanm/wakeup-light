import SwiftUI

/// The wake-up light: a full-screen fill that fades from black to pure white (#FFFFFF), edge to
/// edge, while the ramp raises the hardware brightness. Tapping anywhere dismisses it. The
/// buttons sit on top, so pressing Snooze doesn't also dismiss.
struct WakeUpLightView: View {
    @Environment(AlarmManager.self) private var alarm

    var body: some View {
        let level = alarm.ramp.canvasLevel

        ZStack {
            Color(white: level)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { alarm.dismiss() }
                .accessibilityLabel("Wake-up light")
                .accessibilityHint("Double-tap to dismiss")
                .accessibilityAddTraits(.isButton)

            VStack {
                Spacer()
                HStack(spacing: 24) {
                    if alarm.canSnooze {
                        LightButton(title: "Snooze", systemImage: "zzz") { alarm.snooze() }
                    }
                    LightButton(title: alarm.isTestRunning ? "End Test" : "Dismiss",
                                systemImage: "sun.max") { alarm.dismiss() }
                }
                .padding(.bottom, 28)
            }
        }
    }
}

/// Large, low-contrast buttons that can be read on both the dark start and the white end of the ramp.
private struct LightButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .frame(minWidth: 220, minHeight: 76)
                .foregroundStyle(Color.gray)
                .background(Color.gray.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(Color.gray.opacity(0.45), lineWidth: 2))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
