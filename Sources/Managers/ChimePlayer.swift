import AVFoundation
import Observation

/// The gentle built-in alarm chime.
///
/// The sound is synthesized at first launch and written to `Library/Sounds/`, so the repo
/// holds no audio files. That folder is also where `UNNotificationSound(named:)` looks, so
/// the backup notification uses the same chime.
@MainActor
@Observable
final class ChimePlayer {
    nonisolated static let fileName = "gentle-chime.wav"

    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var previewPlayer: AVAudioPlayer?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

    init() {
        Self.installSoundFileIfNeeded()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleInterruption(typeRaw: type, optionsRaw: options)
            }
        }
    }

    /// Loops the chime, fading from very quiet to full volume over `fadeIn` seconds.
    /// The `.playback` category plays even with the Ring/Silent switch on silent, and the
    /// `audio` background mode keeps it playing if the phone is locked while it sounds.
    func play(fadeIn: TimeInterval = 30) {
        guard !isPlaying else { return }
        do {
            try activateSession()
            let player = try AVAudioPlayer(contentsOf: Self.soundURL)
            player.numberOfLoops = -1
            player.volume = 0.05
            player.prepareToPlay()
            player.play()
            player.setVolume(1.0, fadeDuration: fadeIn)
            self.player = player
            isPlaying = true
        } catch {
            print("ChimePlayer: could not play chime: \(error)")
        }
    }

    func stop() {
        player?.stop()
        player = nil
        previewPlayer?.stop()
        previewPlayer = nil
        guard isPlaying else { return }
        isPlaying = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Plays the chime once, for the Settings screen.
    func preview() {
        guard !isPlaying else { return }
        do {
            try activateSession()
            let player = try AVAudioPlayer(contentsOf: Self.soundURL)
            player.volume = 0.7
            player.play()
            previewPlayer = player
        } catch {
            print("ChimePlayer: could not preview chime: \(error)")
        }
    }

    // MARK: Private

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.duckOthers])
        try session.setActive(true)
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, AVAudioSession.InterruptionType(rawValue: typeRaw) == .ended,
              isPlaying else { return }
        let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
        // After a phone call, for example, resume the alarm if iOS says that's appropriate.
        if options.contains(.shouldResume) {
            try? AVAudioSession.sharedInstance().setActive(true)
            player?.play()
        }
    }

    // MARK: Sound file

    nonisolated static var soundsDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sounds", isDirectory: true)
    }

    nonisolated static var soundURL: URL {
        soundsDirectory.appendingPathComponent(fileName)
    }

    nonisolated static func installSoundFileIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: soundURL.path) else { return }
        do {
            try fm.createDirectory(at: soundsDirectory, withIntermediateDirectories: true)
            try ChimeSynth.wavData().write(to: soundURL, options: .atomic)
        } catch {
            print("ChimePlayer: could not write chime: \(error)")
        }
    }
}

/// Synthesizes a soft, rising C-major arpeggio (C5 E5 G5 C6) with bell-like decay as a
/// 16-bit mono PCM WAV file, about 4 seconds long, that loops seamlessly.
enum ChimeSynth {
    static let sampleRate = 44_100

    static func wavData(duration: Double = 4.0) -> Data {
        let sr = Double(sampleRate)
        let count = Int(sr * duration)
        let notes: [(frequency: Double, start: Double)] = [
            (523.25, 0.0), (659.25, 0.4), (783.99, 0.8), (1046.50, 1.2),
        ]

        var samples = [Double](repeating: 0, count: count)
        for note in notes {
            let first = Int(note.start * sr)
            for i in first..<count {
                let t = Double(i - first) / sr
                let envelope = min(1, t / 0.008) * exp(-t * 1.8)    // soft attack, bell decay
                let tone = sin(2 * .pi * note.frequency * t)
                    + 0.25 * sin(2 * .pi * 2 * note.frequency * t) * exp(-t * 3)
                samples[i] += envelope * tone
            }
        }

        // Fade the last 0.3 s to silence, so the loop point doesn't click.
        let fadeCount = Int(0.3 * sr)
        for k in 0..<fadeCount {
            samples[count - 1 - k] *= Double(k) / Double(fadeCount)
        }

        let peak = samples.map { abs($0) }.max() ?? 1
        let scale = 0.6 / max(peak, 0.0001)

        var pcm = Data(capacity: count * 2)
        for sample in samples {
            var value = Int16(clamping: Int((sample * scale * Double(Int16.max)).rounded())).littleEndian
            withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
        }

        var data = Data()
        func append(_ string: String) { data.append(contentsOf: Array(string.utf8)) }
        func append32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }

        append("RIFF"); append32(UInt32(36 + pcm.count)); append("WAVE")
        append("fmt "); append32(16)
        append16(1)                                  // PCM
        append16(1)                                  // mono
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))             // byte rate
        append16(2)                                  // block align
        append16(16)                                 // bits per sample
        append("data"); append32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
