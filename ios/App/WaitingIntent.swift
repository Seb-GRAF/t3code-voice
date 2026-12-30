import AppIntents
import UIKit

/// "Qu'est-ce qui m'attend dans T3 Voix ?", asked to Siri, by the Action Button or by an automation.
/// iOS says the answer without opening the app, also on a locked iPhone. No conversation starts.
struct WaitingIntent: AppIntent {
    static let title: LocalizedStringResource = "Ce qui m'attend"
    static let description = IntentDescription("Dit quels threads attendent ta réponse, sans ouvrir l'app.")

    /// Nobody waits longer for an answer they asked aloud.
    private static let transport = URLSessionTransport(timeout: 10)

    @MainActor
    func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
        let answer: String
        do {
            let page = try await CompanionClient(transport: Self.transport, store: Services.store).threads()
            answer = spokenWaiting(
                in: page.threads,
                previews: Services.settings.previews,
                isUnlocked: UIApplication.shared.isProtectedDataAvailable
            )
        } catch {
            answer = companionMessage(for: error)
        }
        return .result(value: answer, dialog: "\(answer)")
    }
}
