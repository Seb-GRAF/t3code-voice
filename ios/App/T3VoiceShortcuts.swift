import AppIntents

/// The Siri phrases and the shortcuts the Action Button can run. "T3 Voix" is the spoken
/// name of the app (`INAlternativeAppNames` in project.yml). Siri in English uses the phrases
/// of `en.lproj/AppShortcuts.strings`.
struct T3VoiceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSessionIntent(),
            phrases: [
                "\(.applicationName)",
                "Parler à \(.applicationName)",
                "Démarre \(.applicationName)",
            ],
            shortTitle: "Parler à T3",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: WaitingIntent(),
            phrases: [
                "Qu'est-ce qui m'attend dans \(.applicationName)",
                "Qu'est-ce qui m'attend sur \(.applicationName)",
                "Qui m'attend dans \(.applicationName)",
            ],
            shortTitle: "Ce qui m'attend",
            systemImageName: "questionmark.bubble"
        )
    }
}
