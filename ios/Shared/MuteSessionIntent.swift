import AppIntents

/// The Mute/Unmute button of the Live Activity. Like the End button, it runs in the app,
/// which holds the call.
struct MuteSessionIntent: LiveActivityIntent, AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Ouvrir ou fermer le micro"

    init() {}

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await Services.session.toggleMute()
        #endif
        return .result()
    }
}
