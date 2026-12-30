import AppIntents

/// "Refuser" under what an agent wants to do, on the Live Activity. To allow it opens the app, which
/// asks for Face ID.
struct RefuseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Refuser à un agent"
    static let isDiscoverable = false

    @Parameter(title: "Demande")
    var ask: String

    init() {}

    init(ask: String) {
        self.ask = ask
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await Services.lockScreen.refuse(ask)
        #endif
        return .result()
    }
}
