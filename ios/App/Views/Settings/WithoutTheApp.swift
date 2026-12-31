import SwiftUI

/// The ways to reach T3 that iOS gives outside the app. The names of its own buttons are the ones
/// it shows in French.
struct WithoutTheApp: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            way("siri", "Siri", "« Dis Siri, T3 Voix » lance l'appel. « Dis Siri, qu'est-ce qui m'attend dans T3 Voix ? » te répond sans appel.")
            way(
                "button.angledtop.vertical.left",
                "Bouton Action",
                "Dans Réglages > Bouton Action, prends Raccourci, puis choisis « Parler à T3 » ou « Ce qui m'attend »."
            )
            way(
                "switch.2",
                "Centre de contrôle",
                "Ouvre-le, touche +, puis Ajouter une commande, et choisis « Parler à T3 ». Pour « Ce qui m'attend », choisis Exécuter un raccourci."
            )
            way(
                "square.and.arrow.up",
                "Partager",
                "Dans Photos, Safari ou après une capture, touche Partager, puis T3 Voice. Choisis le thread : ça part sans ouvrir l'app."
            )
            way(
                "airpods.pro",
                "AirPods",
                settings.keepsMusic
                    ? "Pendant l'appel, appuie sur la tige, attends une seconde, appuie encore : le micro s'ouvre, ou se ferme."
                    : "Pendant l'appel, un appui sur la tige ouvre le micro, un autre le ferme."
            )
            Text("Un iPhone verrouillé demande d'abord à être déverrouillé pour lancer l'appel.")
                .font(.footnote)
                .foregroundStyle(Color.inkSoft)
                .scenePadding(.horizontal)
                .padding(.top, 6)
        }
    }

    private func way(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Color.ink)
                .frame(width: 32)
                .accessibilityHidden(true)
            SettingsLabel(title: title, detail: detail)
        }
        .scenePadding(.horizontal)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
