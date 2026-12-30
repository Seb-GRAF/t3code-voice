import SwiftUI

/// How the user talks to T3. The sheet first leaves the orb free above it, to try a microphone
/// mode at once.
struct SettingsView: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(Voices.self) private var voices
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsTitle("Alertes")
                    AlertSettings()
                    SettingsTitle("Micro")
                    MicrophoneModes()
                    SettingsTitle("Appel")
                    call
                    SettingsTitle("Sans ouvrir l'app")
                    WithoutTheApp()
                    SettingsTitle("Orbe")
                    orb
                    if let catalog = store.catalog {
                        SettingsTitle("Nouveaux threads")
                        NewThreadModelRow(catalog: catalog)
                    }
                    SettingsTitle("Ton Mac")
                    MacSettings()
                }
                .padding(.bottom, 24)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("Réglages")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .task { await voices.load() }
        .onChange(of: settings.callPreferences) { Task { await session.sendPreferences() } }
    }

    private var call: some View {
        @Bindable var settings = settings
        return VStack(spacing: 0) {
            VoiceRow()
            SettingsToggle(
                title: "Appeler dès l'ouverture",
                detail: "Sinon, touche l'orbe pour appeler.",
                isOn: $settings.callsOnOpening
            )
            SettingsToggle(
                title: "Face ID avant chaque appel",
                detail: "Sinon, ton iPhone déverrouillé suffit. Autoriser un agent le demande toujours.",
                isOn: Binding { settings.asksFaceID } set: { on in Task { await session.setAsksFaceID(on) } }
            )
            SettingsToggle(
                title: "Démarrer sur le haut-parleur",
                detail: "Sans AirPods ni casque.",
                isOn: $settings.startsOnSpeaker
            )
            SettingsToggle(
                title: "Annoncer les tâches terminées",
                detail: "Sinon, tu les vois dans l'app. T3 te dit toujours les questions et les échecs.",
                isOn: $settings.announcesFinished
            )
            SettingsToggle(
                title: "Bips d'attente",
                detail: "Deux bips graves tant que T3 cherche.",
                isOn: Binding { settings.playsWaitingSound } set: { session.setPlaysWaitingSound($0) }
            )
            SettingsToggle(
                title: "Garder l'écran allumé",
                detail: "Pendant l'appel, dans l'app.",
                isOn: $settings.keepsScreenOn
            )
            // Next to the menu, large text has no room left.
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 14))
            row {
                SettingsLabel(
                    title: "Afficher les aperçus",
                    detail: "Ce qu'un thread te demande, sur l'écran verrouillé et dans la réponse de Siri."
                )
                Picker("Afficher les aperçus", selection: $settings.previews) {
                    ForEach(Previews.allCases, id: \.self) { Text($0.title) }
                }
                .labelsHidden()
                .tint(.inkSoft)
                .fixedSize()
            }
            .scenePadding(.horizontal)
            .padding(.vertical, 10)
        }
    }

    private var orb: some View {
        @Bindable var settings = settings
        return VStack(spacing: 0) {
            OrbMatters()
            SettingsToggle(
                title: "Threads autour de l'orbe",
                detail: "Ceux qui t'attendent et ceux qui tournent. Touche-en un pour l'ouvrir.",
                isOn: $settings.showsThreadsAround
            )
            SettingsToggle(
                title: "Animations calmes",
                detail: "L'orbe bouge moins et use moins la batterie.",
                isOn: $settings.isCalm
            )
            SettingsToggle(
                title: "Vibrations",
                detail: "Quand tu touches l'orbe, quand le micro s'ouvre ou se ferme, et quand une demande arrive à un thread.",
                isOn: $settings.vibrates
            )
        }
    }
}

/// What the orb is made of, each on a small one.
private struct OrbMatters: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            ForEach(OrbMatter.allCases, id: \.self) { matter in
                let isChosen = matter == settings.orbMatter
                Button { settings.orbMatter = matter } label: {
                    HStack(spacing: 16) {
                        OrbView(mood: .rest, matter: matter, character: settings.character)
                            .frame(width: 44 * OrbView.margin, height: 44 * OrbView.margin)
                            .frame(width: 44, height: 44)
                            .allowsHitTesting(false)
                        SettingsLabel(title: matter.title, detail: matter.detail)
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.yours)
                            .opacity(isChosen ? 1 : 0)
                    }
                    .scenePadding(.horizontal)
                    .padding(.vertical, 10)
                    .contentShape(.rect)
                }
                .buttonStyle(.row)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
            if settings.orbMatter == .character { CharacterSettings().transition(.opacity) }
        }
        .animation(.smooth(duration: 0.3), value: settings.orbMatter)
        .sensoryFeedback(.selection, trigger: settings.orbMatter)
    }
}

private extension Previews {
    var title: String {
        switch self {
        case .always: "Toujours"
        case .whenUnlocked: "Si déverrouillé"
        case .never: "Jamais"
        }
    }
}

private extension OrbMatter {
    var title: String {
        switch self {
        case .silk: "Soie"
        case .glass: "Verre"
        case .character: "Personnage"
        }
    }

    var detail: String {
        switch self {
        case .silk: "Une pelote de fils, tes threads sont ses nœuds."
        case .glass: "Une goutte de lumière, tes threads sont des perles."
        case .character: "Une pelote qui te regarde, tes threads sont ses balles de laine."
        }
    }
}

struct SettingsTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.inkSoft)
            .scenePadding(.horizontal)
            .padding(.top, 22)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A name, and one line that says what it does.
struct SettingsLabel: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body).foregroundStyle(Color.ink)
            Text(detail).font(.subheadline).foregroundStyle(Color.inkSoft)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { SettingsLabel(title: title, detail: detail) }
            .tint(.yours)
            .scenePadding(.horizontal)
            .padding(.vertical, 10)
    }
}
