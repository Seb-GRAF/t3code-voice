import AVFoundation
import UIKit
import WebRTC

/// One WebRTC call to the voice engine: the microphone, the audio session, and the
/// `oai-events` data channel. The audio session is activated at start, in the foreground,
/// and only deactivated by `hangUp`. Mute is done in software: the microphone track sends
/// silence, as it does from the start, and the audio session stays as it is.
@MainActor
final class WebRTCCall: VoiceCall {
    private static let factory = makeFactory(audioDevice: nil)
    private nonisolated static let musicAudio = MusicAudio(queue: slowWork)
    private static let musicFactory = makeFactory(audioDevice: musicAudio)
    /// Closing a connection, and turning the audio session on or off, can each hold a thread for a
    /// second. They run here one after the other: a new call waits for the end of the last one.
    private nonisolated static let slowWork = DispatchQueue(label: "t3voice.call", qos: .userInitiated)

    private let keepsMusic: Bool
    private let callWord: CallWord?
    private var peer: RTCPeerConnection?
    /// The connection that dropped, until a new one works: it keeps the microphone running,
    /// which iOS does not let an app start again from the background.
    private var droppedPeer: RTCPeerConnection?
    private var dataChannel: RTCDataChannel?
    private var microphone: RTCAudioTrack?
    private var routeObserver: NSObjectProtocol?
    private var muteObserver: NSObjectProtocol?
    /// WebRTC keeps only a weak reference to its delegate.
    private var observer: CallObserver?
    private var onEvent: (@MainActor (VoiceCallEvent) async -> Void)?
    private var hungUp = false
    /// Only the call that activated the audio session deactivates it.
    private var audioActive = false
    private var routeChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var openingObserver: NSObjectProtocol?
    private var musicWatch: Task<Void, Error>?
    private var listening: Task<Void, Error>?
    private var heard = VoiceMeter()
    private var spoken = VoiceMeter()
    private var levelsReadAt = Date.distantPast

    init(keepsMusic: Bool, callWord: CallWord?) {
        self.keepsMusic = keepsMusic
        self.callWord = callWord
    }

    func start(onEvent: @escaping @MainActor (VoiceCallEvent) async -> Void) async throws -> String {
        guard await AVAudioApplication.requestRecordPermission() else { throw VoiceCallError.microphoneDenied }
        self.onEvent = onEvent
        watchInterruptions()
        return try await connect()
    }

    func reconnect() async throws -> String {
        // The peer of a failed try never ran the microphone.
        if droppedPeer == nil { droppedPeer = peer } else { close(peer) }
        return try await connect()
    }

    private func connect() async throws -> String {
        do {
            // End may come while iOS asks for the microphone, or while WebRTC makes the offer.
            try stopIfHungUp()
            if !audioActive { try await activateAudioSession() }
            let observer = CallObserver { [weak self] event in
                if event == .sessionStarted { self?.closeDroppedPeer() }
                await self?.onEvent?(event)
            }
            self.observer = observer
            stopWatching()
            watchHeadset(observer: observer)
            if keepsMusic { watchMusic(observer: observer) }
            let peer = try makePeer(observer: observer)
            watchRouteChanges(observer: observer)
            let offer = try await peer.makeOffer()
            try stopIfHungUp()
            try await peer.setLocal(offer)
            try stopIfHungUp()
            // The offer goes out now: the voice engine does not need every ICE candidate.
            guard let sdp = peer.localDescription?.sdp else { throw VoiceCallError.failed }
            return sdp
        } catch let error as VoiceCallError {
            throw error
        } catch {
            throw VoiceCallError.failed
        }
    }

    func disconnect() {
        stopWatching()
        microphone?.isEnabled = false
        microphone = nil
        dataChannel?.delegate = nil
        let channel = dataChannel
        dataChannel = nil
        Self.slowWork.async {
            try? AVAudioApplication.shared.setInputMuted(false)
            channel?.close()
        }
        close(peer)
        peer = nil
        closeDroppedPeer()
        observer = nil
    }

    /// iOS does not always say that an interruption ended, and WebRTC waits for that before it
    /// activates the audio session again: this says it.
    func takeAudioBack() async -> Bool {
        await withCheckedContinuation { [keepsMusic] continuation in
            Self.slowWork.async {
                let audio = RTCAudioSession.sharedInstance()
                if !audio.isActive {
                    NotificationCenter.default.post(
                        name: AVAudioSession.interruptionNotification,
                        object: nil,
                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
                    )
                }
                if keepsMusic, audio.isActive { try? Self.musicAudio.start() }
                continuation.resume(returning: audio.isActive)
            }
        }
    }

    func accept(answer: String) async throws {
        guard let peer else { throw VoiceCallError.failed }
        do {
            try await peer.setRemote(RTCSessionDescription(type: .answer, sdp: answer))
        } catch {
            throw VoiceCallError.failed
        }
    }

    func setSpeaker(_ on: Bool) throws {
        let audio = RTCAudioSession.sharedInstance()
        audio.lockForConfiguration()
        defer { audio.unlockForConfiguration() }
        try audio.overrideOutputAudioPort(on ? .speaker : .none)
    }

    var output: AudioOutput {
        let port = AVAudioSession.sharedInstance().currentRoute.outputs.first
        return switch port?.portType {
        case .builtInSpeaker?: .speaker
        case .builtInReceiver?, nil: .iPhone
        default: port!.portName.contains("AirPods") ? .airPods : .headset
        }
    }

    func hangUp() {
        hungUp = true
        release()
    }

    func setMuted(_ muted: Bool) {
        microphone?.isEnabled = !muted
        if keepsMusic {
            if muted { Self.musicAudio.delay = 0 }
        } else {
            // Keeps the AirPods' own mute state, and the system's mute sound, in step. The whole app
            // then hears nothing, also the listener of the call word.
            try? AVAudioApplication.shared.setInputMuted(muted)
        }
    }

    func setSilenced(_ silenced: Bool) {
        (peer?.receivers.first?.track as? RTCAudioTrack)?.isEnabled = !silenced
    }

    /// WebRTC gives apps no sound samples, only a running total of the sound energy on each
    /// side, which it computes again every 50 ms at most.
    func levels() -> VoiceLevels {
        if let peer, Date().timeIntervalSince(levelsReadAt) >= 0.05 {
            levelsReadAt = Date()
            peer.statistics { [weak self] report in
                let totals = report.statistics.values.map(SoundTotal.init)
                Task { @MainActor in self?.read(totals) }
            }
        }
        return VoiceLevels(user: spoken.level, assistant: heard.level)
    }

    private func read(_ totals: [SoundTotal]) {
        for total in totals {
            switch total.type {
            case "media-source": spoken.read(energy: total.energy, seconds: total.seconds)
            case "inbound-rtp": heard.read(energy: total.energy, seconds: total.seconds)
            default: break
            }
        }
    }

    /// Reports the AirPods taken out, and the stem pressed when iOS passes it to the app.
    private func watchHeadset(observer: CallObserver) {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak observer] notification in
            let info = notification.userInfo ?? [:]
            let reason = (info[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            let previous = info[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let outputs = previous?.outputs.map(\.portType) ?? []
            if AudioRoute.headsetLost(reason: reason, previousOutputs: outputs) { observer?.report(.headsetLost) }
        }
        // On a stem press, iOS mutes or unmutes the input itself, then posts this. It refuses the
        // press of an app that observes this before it made the shared instance.
        let application = AVAudioApplication.shared
        muteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioApplication.inputMuteStateChangeNotification,
            object: nil,
            queue: nil
        ) { [weak observer] _ in
            observer?.report(.headsetMuteChanged(muted: application.isInputMuted))
        }
    }

    /// Over music, iOS gives the stem of the AirPods to the app that plays it.
    private func watchMusic(observer: CallObserver) {
        musicWatch = Task.detached { [weak observer] in
            let audio = AVAudioSession.sharedInstance()
            var isOn = audio.isOtherAudioPlaying
            while true {
                try await Task.sleep(for: .milliseconds(200))
                guard audio.isOtherAudioPlaying != isOn else { continue }
                isOn.toggle()
                observer?.report(.musicToggled)
            }
        }
    }

    /// The dictation writes the word up to 0.6 s after it. The call then gets the microphone 0.7 s
    /// late, with what the user said right after the word.
    private func listen(for word: CallWord) -> AsyncStream<AVAudioPCMBuffer>.Continuation {
        let (sound, microphone) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self, bufferingPolicy: .bufferingNewest(10))
        listening = Task { [weak self] in
            try await CallWordListener(word: word).listen(to: sound) { event in
                guard let self else { return }
                if event == .called, self.microphone?.isEnabled == false { Self.musicAudio.delay = 33_600 }
                observer?.report(event)
            }
        }
        return microphone
    }

    /// After a phone call that the user answered, iOS often says nothing: the app then comes back
    /// when it opens.
    private func watchInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let info = notification.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if type == .began {
                Task { @MainActor in await self?.pause() }
            } else if options.contains(.shouldResume) {
                Task { @MainActor in await self?.onEvent?(.canResume) }
            }
        }
        openingObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in await self?.onEvent?(.canResume) }
        }
    }

    /// iOS suspends an app that has no sound, unless it asks for more time: about 30 s.
    private func pause() async {
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask { app.endBackgroundTask(task) }
        await onEvent?(.interrupted)
        app.endBackgroundTask(task)
    }

    private func stopIfHungUp() throws {
        guard hungUp else { return }
        release()
        throw VoiceCallError.failed
    }

    private func closeDroppedPeer() {
        close(droppedPeer)
        droppedPeer = nil
    }

    private func close(_ peer: RTCPeerConnection?) {
        Self.slowWork.async { peer?.close() }
    }

    private func stopWatching() {
        for token in [routeObserver, muteObserver, routeChangeObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(token)
        }
        routeObserver = nil
        muteObserver = nil
        routeChangeObserver = nil
        musicWatch?.cancel()
    }

    /// Closes the microphone at once, then the connection, and deactivates the audio session.
    private func release() {
        disconnect()
        for token in [interruptionObserver, openingObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(token)
        }
        listening?.cancel()
        guard audioActive else { return }
        audioActive = false
        Self.slowWork.async { [keepsMusic] in
            if keepsMusic { Self.musicAudio.stop() }
            let audio = RTCAudioSession.sharedInstance()
            audio.isAudioEnabled = false
            audio.lockForConfiguration()
            try? audio.setActive(false)
            audio.unlockForConfiguration()
        }
    }

    /// `.playAndRecord` / `.voiceChat` / `.allowBluetoothHFP`, with WebRTC in manual audio:
    /// the app, not WebRTC, decides when the audio session is active. With the user's music,
    /// `.default` and `MusicAudio.options`: iOS mixes in no other mode, and refuses to lower the
    /// music from the background with `.defaultToSpeaker` or `.allowBluetoothHFP`.
    private func activateAudioSession() async throws {
        let microphone = keepsMusic ? callWord.map(listen) : nil
        try await withCheckedThrowingContinuation { [keepsMusic] (continuation: CheckedContinuation<Void, Error>) in
            Self.slowWork.async {
                let audio = RTCAudioSession.sharedInstance()
                audio.useManualAudio = true
                audio.isAudioEnabled = false
                let config = RTCAudioSessionConfiguration.webRTC()
                config.category = AVAudioSession.Category.playAndRecord.rawValue
                config.mode = (keepsMusic ? AVAudioSession.Mode.default : .voiceChat).rawValue
                config.categoryOptions = keepsMusic ? MusicAudio.options : [.allowBluetoothHFP]
                RTCAudioSessionConfiguration.setWebRTC(config)
                audio.lockForConfiguration()
                defer { audio.unlockForConfiguration() }
                let isMusicOn = audio.session.isOtherAudioPlaying
                do {
                    try audio.setConfiguration(config, active: true)
                    if keepsMusic {
                        try? audio.session.setPrefersEchoCancelledInput(true)
                        Self.musicAudio.onVoice = Self.lowerMusic
                        Self.musicAudio.microphone = microphone
                        try Self.musicAudio.start()
                    }
                } catch {
                    return continuation.resume(throwing: error)
                }
                // Otherwise iOS mutes the vibrations while the call records.
                try? audio.session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                // Each session starts on the earpiece or the headset, even if the last one used the speaker.
                // Over music without a headset, it starts on the speaker: the music follows the voice.
                let isOnEarpiece = audio.currentRoute.outputs.first?.portType == .builtInReceiver
                try? audio.overrideOutputAudioPort(keepsMusic && isMusicOn && isOnEarpiece ? .speaker : .none)
                audio.isAudioEnabled = true
                continuation.resume()
            }
        }
        audioActive = true
    }

    private nonisolated static func lowerMusic(_ isLow: Bool) {
        slowWork.async {
            let audio = RTCAudioSession.sharedInstance()
            audio.lockForConfiguration()
            defer { audio.unlockForConfiguration() }
            let options = isLow ? MusicAudio.options.union(.duckOthers) : MusicAudio.options
            try? audio.setCategory(.playAndRecord, mode: .default, options: options)
        }
    }

    private static func makeFactory(audioDevice: RTCAudioDevice?) -> RTCPeerConnectionFactory {
        RTCInitializeSSL()
        let factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil, audioDevice: audioDevice)
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreVPNNetworkAdapter = true
        factory.setOptions(options)
        return factory
    }

    /// iOS drops the speaker when a headset comes or goes. It never turns the speaker on by
    /// itself: without `.defaultToSpeaker`, the voice goes to the earpiece when a headset goes away.
    private func watchRouteChanges(observer: CallObserver) {
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak observer] _ in
            observer?.report(.routeChanged)
        }
    }

    private func makePeer(observer: CallObserver) throws -> RTCPeerConnection {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        config.iceInactiveTimeout = 25_000
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let factory = keepsMusic ? Self.musicFactory : Self.factory
        guard let peer = factory.peerConnection(with: config, constraints: constraints, delegate: observer) else {
            throw VoiceCallError.failed
        }
        let microphone = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "mic")
        microphone.isEnabled = false
        peer.add(microphone, streamIds: ["t3voice"])
        self.microphone = microphone
        let channel = peer.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
        channel?.delegate = observer
        self.peer = peer
        dataChannel = channel
        return peer
    }
}

/// WebRTC and the audio session call back on their own threads: this passes the events that
/// matter to the main actor, in the order they came, and only the first one that ends the
/// call (the data channel closes right after `session.closed`). What was said goes to the
/// captions on screen, and nowhere else.
private final class CallObserver: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    private let events: AsyncStream<VoiceCallEvent>.Continuation
    private let lock = NSLock()
    private var ended = false
    private var reader = CallMessageReader()
    private var dropping: Task<Void, Error>?
    private var dropped = false

    init(onEvent: @escaping @MainActor (VoiceCallEvent) async -> Void) {
        let (stream, events) = AsyncStream.makeStream(of: VoiceCallEvent.self)
        self.events = events
        super.init()
        Task { @MainActor in
            // Each in its own task: a slow request to the companion must not hold the next event.
            for await event in stream { Task { await onEvent(event) } }
        }
    }

    deinit {
        events.finish()
    }

    func report(_ event: VoiceCallEvent) {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return }
        if event == .sessionClosed || event == .lost { ended = true }
        events.yield(event)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor in follow(newState) }
    }

    @MainActor
    private func follow(_ state: RTCPeerConnectionState) {
        switch state {
        case .connected:
            dropping?.cancel()
            if dropped { report(.recovered) }
            dropped = false
        case .disconnected:
            dropping = Task { @MainActor [weak self] in
                try await Task.sleep(for: .seconds(3))
                self?.dropped = true
                self?.report(.dropped)
                try await Task.sleep(for: .seconds(13))
                self?.report(.lost)
            }
        case .failed:
            report(.lost)
        default:
            break
        }
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed { report(.lost) }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        reader.read(buffer.data).forEach(report)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

/// The sound of one side of the call since it started, in WebRTC's statistics.
private struct SoundTotal: Sendable {
    let type: String
    let energy: Double
    let seconds: Double

    init(_ statistics: RTCStatistics) {
        type = statistics.type
        energy = statistics.values["totalAudioEnergy"] as? Double ?? 0
        seconds = statistics.values["totalSamplesDuration"] as? Double ?? 0
    }
}

private extension RTCPeerConnection {
    func makeOffer() async throws -> RTCSessionDescription {
        try await withCheckedThrowingContinuation { continuation in
            offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { sdp, error in
                if let sdp {
                    continuation.resume(returning: sdp)
                } else {
                    continuation.resume(throwing: error ?? VoiceCallError.failed)
                }
            }
        }
    }

    func setLocal(_ sdp: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            setLocalDescription(sdp) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func setRemote(_ sdp: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            setRemoteDescription(sdp) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}
