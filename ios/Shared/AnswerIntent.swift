import AppIntents

/// A choice under a question of a thread, on the Live Activity. Like the End button, it runs in the
/// app, also while the iPhone is locked.
struct AnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Répondre à un thread"
    static let isDiscoverable = false

    @Parameter(title: "Question")
    var ask: String
    @Parameter(title: "Choix")
    var choice: Int

    init() {}

    init(ask: String, choice: Int) {
        (self.ask, self.choice) = (ask, choice)
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await Services.lockScreen.answer(ask, with: choice)
        #endif
        return .result()
    }
}
