import AVFoundation

/// Plays a sample out loud, also when the iPhone is silent: the user asked to hear it. During a
/// call, it plays with the call's own audio session.
@MainActor
final class SpeakerSample: SamplePlayer {
    private let isInCall: () -> Bool
    private var player: AVAudioPlayer?
    /// Turning the audio session on or off can hold a thread for a second.
    private let slowWork = DispatchQueue(label: "t3voice.sample", qos: .userInitiated)

    init(isInCall: @escaping () -> Bool) {
        self.isInCall = isInCall
    }

    var level: Float {
        guard let player else { return 0 }
        player.updateMeters()
        // The scale of `VoiceMeter`.
        return min(1, max(0, (player.averagePower(forChannel: 0) + 48) / 34))
    }

    func play(_ sample: URL) async {
        guard let (data, _) = try? await URLSession.shared.data(from: sample), let player = try? AVAudioPlayer(data: data) else { return }
        await setSession(active: true)
        self.player = player
        player.isMeteringEnabled = true
        if !Task.isCancelled { player.play() }
        while player.isPlaying, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        player.stop()
        guard self.player === player else { return }
        self.player = nil
        await setSession(active: false)
    }

    private func setSession(active: Bool) async {
        if isInCall() { return }
        await withCheckedContinuation { done in
            slowWork.async {
                let audio = AVAudioSession.sharedInstance()
                if active { try? audio.setCategory(.playback) }
                try? audio.setActive(active, options: active ? [] : .notifyOthersOnDeactivation)
                done.resume()
            }
        }
    }
}
