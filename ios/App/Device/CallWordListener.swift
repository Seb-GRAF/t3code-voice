import AVFoundation
import Speech

/// Waits for the user's word with the dictation of iOS. The sound and the text stay on the iPhone.
struct CallWordListener {
    let word: CallWord

    /// Reports `.called` for each word, and `.talks` when the user says more.
    func listen(to sound: AsyncStream<AVAudioPCMBuffer>, onEvent: @MainActor (VoiceCallEvent) -> Void) async throws {
        let dictation = DictationTranscriber(
            locale: Locale(identifier: "fr-FR"),
            contentHints: [.farField],
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .frequentFinalization],
            attributeOptions: []
        )
        try await AssetInventory.assetInstallationRequest(supporting: [dictation])?.downloadAndInstall()
        // The simulator has no dictation.
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [dictation]) else { return }
        let analyzer = SpeechAnalyzer(modules: [dictation])
        let context = AnalysisContext()
        context.contextualStrings[.general] = [word.text]
        try await analyzer.setContext(context)
        var converter: AVAudioConverter?
        try await analyzer.start(inputSequence: sound.compactMap { buffer in
            if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
            return converter?.convert(buffer).map { AnalyzerInput(buffer: $0) }
        })
        var calls = 0
        var said: [Character] = []
        for try await result in dictation.results {
            let letters = CallWord.letters(of: String(result.text.characters))
            let ends = word.ends(in: letters)
            if ends.count > calls {
                calls = ends.count
                await onEvent(.called)
            } else if !result.isFinal, letters != said, letters.count > ends.last ?? 0 {
                await onEvent(.talks)
            }
            said = letters
            if result.isFinal { calls = 0 }
        }
        await analyzer.cancelAndFinishNow()
    }
}

private extension AVAudioConverter {
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Double(buffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames) + 16) else { return nil }
        var isGiven = false
        convert(to: converted, error: nil) { _, status in
            status.pointee = isGiven ? .noDataNow : .haveData
            defer { isGiven = true }
            return isGiven ? nil : buffer
        }
        return converted
    }
}
