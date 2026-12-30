import SwiftUI

/// When the microphone is open, drawn as the thread of a call from its start to its end.
struct MicrophoneModes: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MicrophoneMode.allCases, id: \.self) { mode in
                let isChosen = mode == settings.microphone
                Button { Task { await session.setMicrophone(mode) } } label: {
                    HStack(spacing: 16) {
                        CallThread(mode: mode, isChosen: isChosen)
                        SettingsLabel(title: mode.title, detail: mode.detail)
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
            VStack(alignment: .leading, spacing: 6) {
                Text("Quand T3 parle, touche l'orbe pour lui couper la parole.")
                if settings.microphone == .hold {
                    Text("Sur les AirPods et l'écran verrouillé, un appui ouvre le micro, un autre le ferme.")
                        .transition(.opacity)
                }
            }
            .font(.footnote)
            .foregroundStyle(Color.inkSoft)
            .scenePadding(.horizontal)
            .padding(.top, 6)
        }
        .animation(.smooth(duration: 0.3), value: settings.microphone)
        .sensoryFeedback(.selection, trigger: settings.microphone)
    }
}

private extension MicrophoneMode {
    var title: String {
        switch self {
        case .tap: "Au toucher"
        case .hold: "Push to talk"
        case .open: "Toujours activé"
        }
    }

    var detail: String {
        switch self {
        case .tap: "Un appui l'ouvre, un autre le ferme."
        case .hold: "Ouvert tant que tu touches l'orbe."
        case .open: "Ouvert dès le début de l'appel."
        }
    }
}

/// Thin while the microphone is closed, thick while it is open. A bead is a touch of the finger.
private struct CallThread: View {
    let mode: MicrophoneMode
    let isChosen: Bool

    var body: some View {
        let color = isChosen ? Color.yours : .inkSoft
        ZStack {
            Capsule().fill(Color.inkSoft.opacity(0.4)).frame(height: 2)
            switch mode {
            case .tap:
                Capsule().fill(color).frame(width: 24, height: 5)
                HStack(spacing: 14) {
                    Circle().fill(color).frame(width: 11, height: 11)
                    Circle().fill(color).frame(width: 11, height: 11)
                }
            case .hold:
                Capsule().fill(color.opacity(0.25)).frame(width: 34, height: 20)
                Capsule().fill(color).frame(width: 24, height: 5)
            case .open:
                Capsule().fill(color).frame(height: 5)
            }
        }
        .frame(width: 52, height: 24)
        .accessibilityHidden(true)
    }
}
