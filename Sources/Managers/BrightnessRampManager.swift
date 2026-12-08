import UIKit
import Observation

// MARK: - Curve & configuration

/// Maps normalized time t ∈ [0, 1] to output [0, 1]. f(0) = 0, f(1) = 1, monotonic.
enum RampCurve: String, Codable, CaseIterable, Identifiable, Sendable {
    case linear
    /// (e^{kt} − 1) / (e^k − 1). The eye responds to light roughly logarithmically,
    /// so an exponential ramp *looks* like a steady sunrise.
    case easeInExponential

    var id: String { rawValue }

    static let exponentialSteepness: Double = 5

    func value(at t: Double) -> Double {
        let t = min(max(t, 0), 1)
        switch self {
        case .linear:
            return t
        case .easeInExponential:
            let k = Self.exponentialSteepness
            return (exp(k * t) - 1) / (exp(k) - 1)
        }
    }

    var displayName: String {
        switch self {
        case .linear: return "Linear"
        case .easeInExponential: return "Ease-In"
        }
    }
}

/// One ramp's parameters. The initializer clamps every value to the product range,
/// so the UI and the Shortcuts intent can't push the engine out of bounds.
struct RampConfiguration: Equatable, Sendable {
    static let startBrightnessRange: ClosedRange<Double> = 0.0...0.20
    static let maxBrightnessRange: ClosedRange<Double> = 0.30...1.0
    static let durationRange: ClosedRange<TimeInterval> = 5...(30 * 60)
    static let canvasLeadInRange: ClosedRange<Double> = 0...0.9

    var startBrightness: Double
    var maxBrightness: Double
    var duration: TimeInterval
    var curve: RampCurve
    /// Share of the eased curve spent fading the canvas black → white while the backlight
    /// stays at `startBrightness`. 0 = the canvas is pure white from the first frame.
    var canvasLeadIn: Double

    init(startBrightness: Double = 0,
         maxBrightness: Double = 1,
         duration: TimeInterval = 600,
         curve: RampCurve = .easeInExponential,
         canvasLeadIn: Double = 0.2) {
        self.startBrightness = startBrightness.clamped(to: Self.startBrightnessRange)
        self.maxBrightness = maxBrightness.clamped(to: Self.maxBrightnessRange)
        self.duration = duration.clamped(to: Self.durationRange)
        self.curve = curve
        self.canvasLeadIn = canvasLeadIn.clamped(to: Self.canvasLeadInRange)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Hardware seams (swapped for fakes in tests)

@MainActor
protocol ScreenBrightnessControlling: AnyObject {
    /// Current backlight 0...1, or nil when there is no screen to read yet.
    var currentBrightness: Double? { get }
    func setBrightness(_ value: Double)
}

/// The backlight of the app's foreground window scene. Same hardware value as
/// `UIScreen.main.brightness`, without the iOS 16 `UIScreen.main` deprecation warning.
/// Brightness changes only take effect while the app is in the foreground.
@MainActor
final class SceneScreenBrightness: ScreenBrightnessControlling {
    private var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    var currentBrightness: Double? { screen.map { Double($0.brightness) } }

    func setBrightness(_ value: Double) {
        screen?.brightness = CGFloat(min(max(value, 0), 1))
    }
}

@MainActor
protocol RampTicker: AnyObject {
    func start(interval: TimeInterval, _ handler: @escaping @MainActor () -> Void)
    func stop()
}

/// A repeating main-thread `Timer`, in `.common` mode so it keeps firing while you touch the screen.
@MainActor
final class TimerTicker: RampTicker {
    private var timer: Timer?

    func start(interval: TimeInterval, _ handler: @escaping @MainActor () -> Void) {
        stop()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { handler() }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Monotonic seconds that keep counting while the device sleeps.
enum MonotonicTime {
    private static let origin = ContinuousClock.now

    static func now() -> TimeInterval {
        let c = (ContinuousClock.now - origin).components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) * 1e-18
    }
}

// MARK: - Ramp engine

/// Fades the canvas to white and moves the hardware backlight from the start brightness to
/// the target brightness along a curve, ticking every 0.1 s.
///
/// - Progress comes from a clock, not from counting ticks, so a late or skipped tick
///   never changes where the ramp ends up.
/// - The user's brightness is saved once, before the first ramp, and kept in UserDefaults.
///   It is restored on dismiss or cancel, after a preview, and at the next launch if the
///   app was killed mid-ramp.
@MainActor
@Observable
final class BrightnessRampManager {
    enum Phase: Equatable { case idle, ramping, holding }
    enum Mode: Equatable { case live, preview }

    static let tickInterval: TimeInterval = 0.1
    static let previewDuration: TimeInterval = 10
    static let previewHoldDuration: TimeInterval = 2
    /// Skip backlight writes smaller than this; the panel can't show them.
    static let minimumBrightnessStep = 0.002
    static let savedBrightnessKey = "BrightnessRampManager.savedUserBrightness"

    // Observable state for the UI.
    private(set) var phase: Phase = .idle
    private(set) var mode: Mode = .live
    private(set) var configuration = RampConfiguration()
    private(set) var progress: Double = 0
    /// 0 = black canvas, 1 = pure white (#FFFFFF).
    private(set) var canvasLevel: Double = 0
    private(set) var backlightLevel: Double = 0
    private(set) var effectiveDuration: TimeInterval = 0

    /// Called once when the ramp reaches the target brightness.
    @ObservationIgnored var onReachedTarget: ((Mode) -> Void)?
    /// Called when a preview finishes on its own and has restored the brightness.
    @ObservationIgnored var onPreviewEnded: (() -> Void)?

    private let screen: any ScreenBrightnessControlling
    private let ticker: any RampTicker
    private let now: () -> TimeInterval
    private let defaults: UserDefaults

    @ObservationIgnored private var rampStartTime: TimeInterval = 0
    @ObservationIgnored private var holdStartTime: TimeInterval?
    @ObservationIgnored private var lastWrittenBrightness: Double?

    init(screen: (any ScreenBrightnessControlling)? = nil,
         ticker: (any RampTicker)? = nil,
         now: @escaping () -> TimeInterval = MonotonicTime.now,
         defaults: UserDefaults = .standard) {
        self.screen = screen ?? SceneScreenBrightness()
        self.ticker = ticker ?? TimerTicker()
        self.now = now
        self.defaults = defaults
    }

    // MARK: Public API

    /// Starts (or restarts) a ramp.
    /// - Parameter alreadyElapsed: resume partway through, e.g. when the app comes back to the
    ///   foreground after the alarm time. Ignored for previews.
    func start(_ configuration: RampConfiguration, mode: Mode = .live, alreadyElapsed: TimeInterval = 0) {
        captureUserBrightnessIfNeeded()

        self.configuration = configuration
        self.mode = mode
        effectiveDuration = mode == .preview ? Self.previewDuration : configuration.duration

        let elapsed = mode == .preview ? 0 : min(max(alreadyElapsed, 0), effectiveDuration)
        rampStartTime = now() - elapsed
        holdStartTime = nil
        lastWrittenBrightness = nil
        phase = .ramping

        ticker.start(interval: Self.tickInterval) { [weak self] in self?.tick() }
        tick() // apply the first frame immediately
    }

    /// The full brightness range and the white fill, squeezed into 10 seconds. Holds at max
    /// for 2 seconds, then restores the user's brightness on its own.
    func startTestRamp(_ configuration: RampConfiguration) {
        start(configuration, mode: .preview)
    }

    /// Ends the ramp, restoring the user's brightness by default.
    func stop(restoreBrightness: Bool = true) {
        ticker.stop()
        resetState()
        if restoreBrightness { restoreUserBrightness() }
    }

    /// Call when the app goes to the background. Tries to restore now, but keeps the saved
    /// value, because a write made while backgrounding may not stick.
    /// `restorePendingBrightnessIfNeeded()` finishes the job when the app is active again.
    func suspendForBackground() {
        guard phase != .idle else { return }
        ticker.stop()
        resetState()
        if let saved = savedUserBrightness { screen.setBrightness(saved) }
    }

    /// Call at launch and whenever the app becomes active. If a ramp was interrupted, puts the
    /// user's brightness back.
    func restorePendingBrightnessIfNeeded() {
        guard phase == .idle else { return }
        restoreUserBrightness()
    }

    // MARK: Engine

    /// One step. `internal` so tests can drive the engine without a real timer.
    func tick() {
        let t = now()
        switch phase {
        case .idle:
            ticker.stop()
        case .ramping:
            let p = effectiveDuration > 0 ? (t - rampStartTime) / effectiveDuration : 1
            apply(progress: p)
            if p >= 1 { enterHold(at: t) }
        case .holding:
            if mode == .preview, let start = holdStartTime, t - start >= Self.previewHoldDuration {
                stop(restoreBrightness: true)
                onPreviewEnded?()
            }
        }
    }

    /// Time progress → (canvas level, backlight).
    ///
    /// With `canvasLeadIn > 0`, the eased curve has two stages:
    /// 1. `[0, lead]`: the canvas fades black → white while the backlight holds at
    ///    `startBrightness`. That covers the dark range below the panel's hardware minimum.
    /// 2. `[lead, 1]`: the canvas stays white while the backlight moves start → max.
    /// With `canvasLeadIn == 0`, the canvas is white at once and only the backlight ramps.
    nonisolated static func levels(at progress: Double, for config: RampConfiguration) -> (canvas: Double, backlight: Double) {
        let eased = config.curve.value(at: progress)
        let lead = config.canvasLeadIn
        let canvas: Double
        let backlightT: Double
        if lead > 0 {
            canvas = min(1, eased / lead)
            backlightT = max(0, (eased - lead) / (1 - lead))
        } else {
            canvas = 1
            backlightT = eased
        }
        let backlight = config.startBrightness + (config.maxBrightness - config.startBrightness) * backlightT
        return (canvas, backlight)
    }

    // MARK: Private

    private func apply(progress rawProgress: Double) {
        let p = min(max(rawProgress, 0), 1)
        let levels = Self.levels(at: p, for: configuration)
        progress = p
        canvasLevel = levels.canvas
        backlightLevel = levels.backlight

        if let last = lastWrittenBrightness,
           abs(last - levels.backlight) < Self.minimumBrightnessStep,
           p < 1 {
            return
        }
        // When launched from a Shortcut, the screen may not have existed at start(); try again.
        captureUserBrightnessIfNeeded()
        screen.setBrightness(levels.backlight)
        lastWrittenBrightness = levels.backlight
    }

    private func enterHold(at time: TimeInterval) {
        phase = .holding
        holdStartTime = time
        // A live ramp has nothing left to animate. A preview keeps ticking to time its hold.
        if mode == .live { ticker.stop() }
        onReachedTarget?(mode)
    }

    private func resetState() {
        phase = .idle
        progress = 0
        canvasLevel = 0
        holdStartTime = nil
        lastWrittenBrightness = nil
    }

    private var savedUserBrightness: Double? {
        get { defaults.object(forKey: Self.savedBrightnessKey) as? Double }
        set {
            if let newValue { defaults.set(newValue, forKey: Self.savedBrightnessKey) }
            else { defaults.removeObject(forKey: Self.savedBrightnessKey) }
        }
    }

    /// Only the first ramp saves, so a restart mid-ramp never stores the ramp's own value.
    private func captureUserBrightnessIfNeeded() {
        guard savedUserBrightness == nil, lastWrittenBrightness == nil,
              let current = screen.currentBrightness else { return }
        savedUserBrightness = current
    }

    private func restoreUserBrightness() {
        guard let saved = savedUserBrightness else { return }
        screen.setBrightness(saved)
        savedUserBrightness = nil
    }
}
