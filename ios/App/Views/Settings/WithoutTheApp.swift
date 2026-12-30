import SwiftUI

/// The ways to talk to T3 that iOS gives outside the app. The names of its own buttons are the ones
/// it shows in French.
struct WithoutTheApp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            way("siri", "Siri", "« Dis Siri, T3 Voix. »")
            way(
                "button.angledtop.vertical.left",
                "Bouton Action",
                "Dans Réglages > Bouton Action, prends Raccourci, puis choisis « Parler à T3 »."
            )
            way(
                "switch.2",
                "Centre de contrôle",
                "Ouvre-le, touche +, puis Ajouter une commande, et choisis « Parler à T3 »."
            )
            way("airpods.pro", "AirPods", "Pendant l'appel, un appui sur la tige ouvre le micro, un autre le ferme.")
            Text("Siri, le bouton et la commande lancent l'appel. Un iPhone verrouillé demande d'abord à être déverrouillé.")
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
