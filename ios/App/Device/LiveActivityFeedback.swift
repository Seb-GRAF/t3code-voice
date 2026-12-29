import ActivityKit
import AVFoundation
import Foundation

/// Shows the session on the Live Activity from the moment it connects, and plays its sounds.
@MainActor
final class LiveActivityFeedback: SessionFeedback {
    // ActivityKit.Activity: the app has its own `Activity` (what T3 runs).
    private var activity: ActivityKit.Activity<VoiceActivityAttributes>?
    private var player: AVAudioPlayer?
    private var actingPlayer: AVAudioPlayer?
    /// What the Live Activity shows. Each event changes its own field and sends the whole
    /// state, so one update never brings back what another replaced.
    private var content = VoiceActivityAttributes.ContentState(live: false, speaker: false, status: "", muted: true)

    func showSpeaker(_ on: Bool) {
        content.speaker = on
        update()
    }

    func show(_ state: SessionState) {
        content.status = state.label ?? ""
        content.live = state.isLive
        content.muted = state != .live(muted: false)
        switch state {
        case .idle:
            end()
        case .authenticating:
            break
        case .connecting:
            start()
        case .live, .reconnecting, .ending:
            update()
        }
    }

    private func start() {
        end()
        activity = try? ActivityKit.Activity.request(
            attributes: VoiceActivityAttributes(startedAt: Date()),
            content: ActivityContent(state: content, staleDate: nil),
            pushType: nil
        )
    }

    private func update() {
        guard let activity else { return }
        let content = self.content
        Task { await activity.update(ActivityContent(state: content, staleDate: nil)) }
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
        player = try? AVAudioPlayer(data: Self.wav(Self.beeps(for: sound)))
        player?.play()
    }

    func playActingSound() {
        // Starts with a silence: the assistant often says a word right after it starts to act.
        let beeps = [(0.0, 0.7), (440, 0.06), (0, 0.12), (440, 0.06), (0, 1.06)]
        actingPlayer = try? AVAudioPlayer(data: Self.wav(beeps, volume: 0.15))
        actingPlayer?.numberOfLoops = 14
        actingPlayer?.play()
    }

    func stopActingSound() {
        actingPlayer?.stop()
        actingPlayer = nil
    }

    /// Each beep's frequency and duration.
    private static func beeps(for sound: SessionSound) -> [(Double, Double)] {
        switch sound {
        case .start: [(880, 0.08), (1320, 0.12)]
        case .microphoneOpen: [(1320, 0.09)]
        case .microphoneClosed: [(660, 0.09)]
        case .lost: [(660, 0.12), (440, 0.2)]
        case .gaveUp: [(660, 0.12), (0, 0.06), (440, 0.12), (0, 0.06), (330, 0.4)]
        }
    }

    /// The beeps as a WAV file made in memory: the app ships no sound file.
    private static func wav(_ beeps: [(Double, Double)], volume: Double = 0.4) -> Data {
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
