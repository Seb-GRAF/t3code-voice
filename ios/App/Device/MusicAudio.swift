import AVFoundation
import WebRTC

/// The sound of a call that leaves the user's music on. WebRTC's own device cleans the microphone
/// the way iOS does for phone calls, which takes the sound away from the other apps.
final class MusicAudio: NSObject, RTCAudioDevice, @unchecked Sendable {
    static let options: AVAudioSession.CategoryOptions = [.mixWithOthers, .allowBluetoothA2DP]
    var onVoice: (@Sendable (Bool) -> Void)?
    /// Takes what the microphone hears, also while it is closed for the call.
    var microphone: AsyncStream<AVAudioPCMBuffer>.Continuation?
    /// How late the call gets the microphone, in frames.
    var delay = 0

    private var engine: AVAudioEngine?
    private var delegate: RTCAudioDeviceDelegate?
    private var recorded = [Int16](repeating: 0, count: 8_192)
    private var lastSecond = [Int16](repeating: 0, count: 48_000)
    private var position = 0
    private var isSpeaking = false
    private var silentFrames = 0

    private(set) var deviceInputSampleRate = 48_000.0
    let deviceOutputSampleRate = 48_000.0
    let inputNumberOfChannels = 1
    let outputNumberOfChannels = 1
    var inputIOBufferDuration: TimeInterval { AVAudioSession.sharedInstance().ioBufferDuration }
    var outputIOBufferDuration: TimeInterval { AVAudioSession.sharedInstance().ioBufferDuration }
    var inputLatency: TimeInterval { AVAudioSession.sharedInstance().inputLatency }
    var outputLatency: TimeInterval { AVAudioSession.sharedInstance().outputLatency }
    var isInitialized: Bool { delegate != nil }
    let isPlayoutInitialized = true
    let isRecordingInitialized = true
    private(set) var isPlaying = false
    private(set) var isRecording = false

    init(queue: DispatchQueue) {
        super.init()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] change in
            let changed = change.object as? AVAudioEngine
            queue.async {
                guard let self, let changed, changed === self.engine else { return }
                try? self.start()
            }
        }
    }

    func start() throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode.outputFormat(forBus: 0)
        let samples = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: deviceOutputSampleRate, channels: 1, interleaved: true)!
        let voice = AVAudioSourceNode(format: samples) { [unowned self] _, time, count, list in play(list, count, at: time) }
        let microphone = AVAudioSinkNode { [unowned self] time, count, list in record(list, count, at: time) }
        let louder = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        ))
        AudioUnitSetParameter(louder.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 10, 0)
        let format = AVAudioFormat(standardFormatWithSampleRate: deviceOutputSampleRate, channels: 1)
        engine.attach(voice)
        engine.attach(louder)
        engine.connect(voice, to: louder, format: format)
        engine.connect(louder, to: engine.mainMixerNode, format: format)
        engine.attach(microphone)
        engine.connect(engine.inputNode, to: microphone, format: input)
        if let listener = self.microphone {
            engine.inputNode.installTap(onBus: 0, bufferSize: 4_800, format: nil) { buffer, _ in listener.yield(buffer) }
        }
        deviceInputSampleRate = input.sampleRate
        if let delegate {
            delegate.dispatchSync {
                delegate.notifyAudioInputInterrupted()
                delegate.notifyAudioOutputInterrupted()
                delegate.notifyAudioInputParametersChange()
            }
        }
        try engine.start()
        self.engine = engine
    }

    func stop() {
        engine?.stop()
        engine = nil
        isSpeaking = false
    }

    private func play(_ list: UnsafeMutablePointer<AudioBufferList>, _ count: AVAudioFrameCount, at time: UnsafePointer<AudioTimeStamp>) -> OSStatus {
        let samples = UnsafeMutableBufferPointer<Int16>(UnsafeMutableAudioBufferListPointer(list)[0])
        if isPlaying, let delegate {
            var flags = AudioUnitRenderActionFlags()
            _ = delegate.getPlayoutData(&flags, time, 0, count, list)
        } else {
            samples.update(repeating: 0)
        }
        if samples.contains(where: { $0 > 300 }) {
            silentFrames = 0
            if !isSpeaking { onVoice?(true) }
            isSpeaking = true
        } else if isSpeaking {
            silentFrames += Int(count)
            guard silentFrames > 72_000 else { return noErr }
            isSpeaking = false
            onVoice?(false)
        }
        return noErr
    }

    private func record(_ list: UnsafePointer<AudioBufferList>, _ count: AVAudioFrameCount, at time: UnsafePointer<AudioTimeStamp>) -> OSStatus {
        guard isRecording, let delegate else { return noErr }
        let samples = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))[0].mData!.assumingMemoryBound(to: Float.self)
        for index in 0..<Int(count) {
            lastSecond[position] = Int16(max(-1, min(1, samples[index])) * 32_767)
            recorded[index] = lastSecond[(position + lastSecond.count - delay) % lastSecond.count]
            position = (position + 1) % lastSecond.count
        }
        return recorded.withUnsafeMutableBytes { bytes in
            var flags = AudioUnitRenderActionFlags()
            var recording = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: count * 2, mData: bytes.baseAddress)
            )
            return delegate.deliverRecordedData(&flags, time, 0, count, &recording, nil, nil)
        }
    }

    func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
        self.delegate = delegate
        return true
    }

    func terminateDevice() -> Bool {
        delegate = nil
        return true
    }

    func initializePlayout() -> Bool { true }
    func initializeRecording() -> Bool { true }

    func startPlayout() -> Bool {
        isPlaying = true
        return true
    }

    func stopPlayout() -> Bool {
        isPlaying = false
        return true
    }

    func startRecording() -> Bool {
        isRecording = true
        return true
    }

    func stopRecording() -> Bool {
        isRecording = false
        return true
    }
}
