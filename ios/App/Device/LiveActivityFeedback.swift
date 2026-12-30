import ActivityKit
import AVFoundation
import UIKit

/// Shows the session on the Live Activity from the moment it connects, and plays its sounds.
@MainActor
final class LiveActivityFeedback: SessionFeedback {
    // ActivityKit.Activity: the app has its own `Activity` (what T3 runs).
    private var activity: ActivityKit.Activity<VoiceActivityAttributes>?
    private let player = SoundPlayer(), actingPlayer = SoundPlayer()
    /// What the Live Activity shows. Each event changes its own field and sends the whole
    /// state, so one update never brings back what another replaced.
    private var content = VoiceActivityAttributes.ContentState(live: false, speaker: false, status: "", muted: true, matter: "")

    init() {
        // What an app that was killed during a call left behind.
        end()
    }

    func show(_ need: VoiceActivityAttributes.Need?, isNew: Bool) {
        content.need = need
        update(alerts: isNew && UIApplication.shared.applicationState != .active)
    }

    func showSpeaker(_ on: Bool) {
        content.speaker = on
        update()
    }

    func show(_ state: SessionState) {
        content.status = state.label ?? ""
        content.live = state.isLive
        content.connecting = state == .connecting || state == .reconnecting
        content.muted = state != .live(muted: false)
        switch state {
        case .idle:
            end()
        case .authenticating:
            break
        case .connecting:
            start()
        case .reconnecting where activity == nil:
            // After a pause that ended it.
            start()
        case .live, .reconnecting, .paused, .ending:
            update()
        }
    }

    /// iOS draws nothing again at a `staleDate` (tried in the simulator), and lets no app start a
    /// Live Activity from the background: it ends once only opening the app resumes the call.
    func endActivity(at date: Date) {
        guard let activity else { return }
        self.activity = nil
        let content = ActivityContent(state: self.content, staleDate: nil)
        Task { await activity.end(content, dismissalPolicy: .after(date)) }
    }

    private func start() {
        end()
        content.matter = Services.settings.orbMatter.rawValue
        activity = try? ActivityKit.Activity.request(
            attributes: VoiceActivityAttributes(startedAt: Date()),
            content: ActivityContent(state: content, staleDate: nil),
            pushType: nil
        )
    }

    private func update(alerts: Bool = false) {
        guard let activity else { return }
        content.matter = Services.settings.orbMatter.rawValue
        let content = self.content
        // The screen lights up. The assistant says it aloud, so the sound is a silence.
        let alert = AlertConfiguration(title: "T3 Voice", body: "Un thread t'attend", sound: .named("Silence.wav"))
        Task {
            await activity.update(ActivityContent(state: content, staleDate: nil), alertConfiguration: alerts ? alert : nil)
        }
    }

    /// Ends every Live Activity of the app, also one left by a killed process: it would show
    /// a microphone that no longer records.
    private func end() {
        activity = nil
        for leftover in ActivityKit.Activity<VoiceActivityAttributes>.activities {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func play(_ sound: SessionSound) {
        player.play { Self.wav(Self.beeps(for: sound)) }
    }

    func playActingSound() {
        // Starts with a silence longer than the ones between two words of the assistant.
        let beeps = [(0.0, 1.2), (440, 0.06), (0, 0.12), (440, 0.06), (0, 0.56)]
        actingPlayer.play(loops: 4) { Self.wav(beeps, volume: 0.15) }
    }

    func stopActingSound() {
        actingPlayer.stop()
    }

    /// Each beep's frequency and duration.
    private nonisolated static func beeps(for sound: SessionSound) -> [(Double, Double)] {
        switch sound {
        case .start: [(880, 0.08), (1320, 0.12)]
        case .microphoneOpen: [(1320, 0.09)]
        case .microphoneClosed: [(660, 0.09)]
        case .lost: [(660, 0.12), (440, 0.2)]
        case .gaveUp: [(660, 0.12), (0, 0.06), (440, 0.12), (0, 0.06), (330, 0.4)]
        }
    }

    /// The beeps as a WAV file made in memory: the app ships no sound file.
    private nonisolated static func wav(_ beeps: [(Double, Double)], volume: Double = 0.4) -> Data {
        let sampleRate = 16_000
        var samples: [Int16] = []
        for (frequency, seconds) in beeps {
            let count = Int(Double(sampleRate) * seconds)
            for index in 0..<count {
                let time = Double(index) / Double(sampleRate)
                // Fades in and out over 5 ms so the beep does not click.
                let fade = min(1, min(time, seconds - time) / 0.005)
                let value = sin(2 * .pi * frequency * time) * fade * volume
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        var wav = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        let dataSize = samples.count * 2
        wav.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataSize))
        wav.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16)) // format chunk size
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2)) // bytes per second
        append(UInt16(2)) // bytes per frame
        append(UInt16(16)) // bits per sample
        wav.append(contentsOf: Array("data".utf8))
        append(UInt32(dataSize))
        for sample in samples { append(sample) }
        return wav
    }
}

/// Starting a sound can hold a thread for 40 ms: it has its own.
private final class SoundPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "t3voice.sound", qos: .userInitiated)
    private var player: AVAudioPlayer?

    func play(loops: Int = 0, _ sound: @escaping @Sendable () -> Data) {
        queue.async { [self] in
            player = try? AVAudioPlayer(data: sound())
            player?.numberOfLoops = loops
            player?.play()
        }
    }

    func stop() {
        queue.async { [self] in
            player?.stop()
            player = nil
        }
    }
}
