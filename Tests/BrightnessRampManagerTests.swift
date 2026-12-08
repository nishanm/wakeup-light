import Foundation
import Testing
@testable import WakeUpLight

// MARK: - Test doubles

@MainActor
private final class FakeScreen: ScreenBrightnessControlling {
    var brightness: Double
    var writes = 0
    init(_ brightness: Double) { self.brightness = brightness }
    var currentBrightness: Double? { brightness }
    func setBrightness(_ value: Double) { brightness = value; writes += 1 }
}

@MainActor
private final class ManualTicker: RampTicker {
    private(set) var isRunning = false
    private var handler: (@MainActor () -> Void)?
    func start(interval: TimeInterval, _ handler: @escaping @MainActor () -> Void) {
        isRunning = true
        self.handler = handler
    }
    func stop() { isRunning = false; handler = nil }
    func fire() { handler?() }
}

@MainActor
private final class FakeClock {
    var t: TimeInterval = 1_000
}

@MainActor
private struct Harness {
    let screen: FakeScreen
    let ticker: ManualTicker
    let clock: FakeClock
    let defaults: UserDefaults
    let ramp: BrightnessRampManager

    init(initialBrightness: Double = 0.42) {
        let screen = FakeScreen(initialBrightness)
        let ticker = ManualTicker()
        let clock = FakeClock()
        let defaults = UserDefaults(suiteName: "tests.\(UUID().uuidString)")!
        self.screen = screen
        self.ticker = ticker
        self.clock = clock
        self.defaults = defaults
        ramp = BrightnessRampManager(screen: screen, ticker: ticker, now: { clock.t }, defaults: defaults)
    }

    func advance(_ seconds: TimeInterval) {
        clock.t += seconds
        ticker.fire()
    }
}

private func approx(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool {
    abs(a - b) < tolerance
}

// MARK: - Curves and configuration

struct RampCurveTests {
    @Test(arguments: RampCurve.allCases)
    func endpointsAndMonotonic(curve: RampCurve) {
        #expect(approx(curve.value(at: 0), 0))
        #expect(approx(curve.value(at: 1), 1))
        var previous = -1.0
        for i in 0...100 {
            let v = curve.value(at: Double(i) / 100)
            #expect(v >= previous)
            previous = v
        }
    }

    @Test func easeInStartsSlowerThanLinear() {
        #expect(RampCurve.easeInExponential.value(at: 0.5) < 0.1)
    }

    @Test func configurationClampsToProductRanges() {
        let c = RampConfiguration(startBrightness: 0.9, maxBrightness: 0.1, duration: 1, canvasLeadIn: 5)
        #expect(c.startBrightness == 0.20)
        #expect(c.maxBrightness == 0.30)
        #expect(c.duration == 5)
        #expect(c.canvasLeadIn == 0.9)
    }

    @Test func fadeFromBlackLevels() {
        let c = RampConfiguration(startBrightness: 0.1, maxBrightness: 0.9, duration: 100, curve: .linear, canvasLeadIn: 0.25)
        let half = BrightnessRampManager.levels(at: 0.125, for: c)
        #expect(approx(half.canvas, 0.5))
        #expect(approx(half.backlight, 0.1))   // the backlight waits while the canvas fades in
        let end = BrightnessRampManager.levels(at: 1, for: c)
        #expect(approx(end.canvas, 1))
        #expect(approx(end.backlight, 0.9))
    }

    @Test func noFadeMeansWhiteImmediately() {
        let c = RampConfiguration(startBrightness: 0, maxBrightness: 1, duration: 100, curve: .linear, canvasLeadIn: 0)
        let start = BrightnessRampManager.levels(at: 0, for: c)
        #expect(start.canvas == 1)
        #expect(start.backlight == 0)
    }

    @Test func nextOccurrenceRollsToTomorrow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 7, minute: 0)))
        let next = try #require(AlarmManager.nextOccurrence(hour: 6, minute: 30, after: now, calendar: calendar))
        #expect(calendar.component(.day, from: next) == 2)
        #expect(calendar.component(.hour, from: next) == 6)
        #expect(calendar.component(.minute, from: next) == 30)
    }
}

// MARK: - Ramp engine

@MainActor
struct BrightnessRampManagerTests {
    private let linear = RampConfiguration(startBrightness: 0.1, maxBrightness: 0.9, duration: 100, curve: .linear, canvasLeadIn: 0)

    @Test func linearRampReachesTargetAndHolds() {
        let h = Harness()
        var reached: BrightnessRampManager.Mode?
        h.ramp.onReachedTarget = { reached = $0 }

        h.ramp.start(linear)
        #expect(h.ramp.phase == .ramping)
        #expect(approx(h.screen.brightness, 0.1))

        h.advance(50)
        #expect(approx(h.screen.brightness, 0.5))

        h.advance(50)
        #expect(h.ramp.phase == .holding)
        #expect(approx(h.screen.brightness, 0.9))
        #expect(reached == .live)
        #expect(!h.ticker.isRunning)
    }

    @Test func dismissRestoresUserBrightness() {
        let h = Harness(initialBrightness: 0.42)
        h.ramp.start(linear)
        h.advance(100)
        h.ramp.stop()
        #expect(h.ramp.phase == .idle)
        #expect(approx(h.screen.brightness, 0.42))
        #expect(h.defaults.object(forKey: BrightnessRampManager.savedBrightnessKey) == nil)
    }

    @Test func restartMidRampKeepsOriginalBrightness() {
        let h = Harness(initialBrightness: 0.42)
        h.ramp.start(linear)
        h.advance(60)                          // the screen is now at the ramp's own value
        h.ramp.stop(restoreBrightness: false)
        h.ramp.start(linear)                   // must not save that value as the user's
        h.ramp.stop()
        #expect(approx(h.screen.brightness, 0.42))
    }

    @Test func testRampIsTenSecondsThenRestores() {
        let h = Harness(initialBrightness: 0.3)
        var ended = false
        h.ramp.onPreviewEnded = { ended = true }

        h.ramp.startTestRamp(RampConfiguration(duration: 1800))
        #expect(h.ramp.effectiveDuration == 10)

        h.advance(10)
        #expect(h.ramp.phase == .holding)
        #expect(approx(h.screen.brightness, 1.0))

        h.advance(BrightnessRampManager.previewHoldDuration)
        #expect(h.ramp.phase == .idle)
        #expect(approx(h.screen.brightness, 0.3))
        #expect(ended)
    }

    @Test func resumesPartwayThrough() {
        let h = Harness()
        h.ramp.start(linear, alreadyElapsed: 75)
        #expect(approx(h.ramp.progress, 0.75))
        #expect(approx(h.screen.brightness, 0.7))
    }

    @Test func lateStartGoesStraightToFullBrightness() {
        let h = Harness()
        h.ramp.start(linear, alreadyElapsed: 500)
        #expect(h.ramp.phase == .holding)
        #expect(approx(h.screen.brightness, 0.9))
    }

    @Test func skipsInvisibleBrightnessWrites() {
        let h = Harness()
        h.ramp.start(RampConfiguration(startBrightness: 0, maxBrightness: 1, duration: 1000, curve: .linear, canvasLeadIn: 0))
        let before = h.screen.writes
        for _ in 0..<10 { h.advance(0.1) }     // +0.001 in total, below the visible step
        #expect(h.screen.writes == before)
    }

    @Test func relaunchAfterCrashRestoresBrightness() {
        let h = Harness(initialBrightness: 0.42)
        h.ramp.start(linear)
        h.advance(100)                          // at 0.9, then the process "dies"

        let relaunched = BrightnessRampManager(screen: h.screen, ticker: ManualTicker(), now: { 0 }, defaults: h.defaults)
        relaunched.restorePendingBrightnessIfNeeded()
        #expect(approx(h.screen.brightness, 0.42))
    }

    @Test func backgroundThenActiveRestores() {
        let h = Harness(initialBrightness: 0.42)
        h.ramp.start(linear)
        h.advance(50)
        h.ramp.suspendForBackground()
        #expect(h.ramp.phase == .idle)
        #expect(!h.ticker.isRunning)
        h.screen.brightness = 0.5               // pretend the write during backgrounding didn't stick
        h.ramp.restorePendingBrightnessIfNeeded()
        #expect(approx(h.screen.brightness, 0.42))
    }
}
