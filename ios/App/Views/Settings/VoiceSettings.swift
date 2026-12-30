import SwiftUI

/// The voice T3 speaks with.
struct VoiceRow: View {
    @Environment(Voices.self) private var voices

    var body: some View {
        NavigationLink { VoicesPage() } label: {
            HStack(spacing: 14) {
                SettingsLabel(title: "Voix", detail: voices.selected?.name ?? "Celle de ton app ChatGPT")
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
            }
            .scenePadding(.horizontal)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
    }
}

/// The voices, each with a sample. The orb above the sheet speaks with the one that plays.
private struct VoicesPage: View {
    @Environment(Voices.self) private var voices
    @Environment(VoiceSessionController.self) private var session

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let list = voices.list, let selected = voices.selected {
                    Text("T3 et ton app ChatGPT ont la même voix : \(selected.name). Un changement s'entend au prochain appel.")
                        .font(.subheadline)
                        .foregroundStyle(Color.inkSoft)
                        .scenePadding(.horizontal)
                    SettingsTitle("Voix françaises")
                    ForEach(list.voices.filter(\.isFrench)) { VoiceChoice(voice: $0) }
                    SettingsTitle("Avec un accent")
                    ForEach(list.voices.filter { !$0.isFrench }) { VoiceChoice(voice: $0) }
                } else if voices.hasFailed {
                    Text("Ton Mac ne donne pas les voix. Codex doit être connecté à ton compte ChatGPT.")
                        .font(.subheadline)
                        .foregroundStyle(Color.broken)
                        .scenePadding(.horizontal)
                    Button("Réessayer") { Task { await voices.load() } }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .scenePadding(.horizontal)
                        .frame(minHeight: 48)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 24)
        }
        .containerBackground(.clear, for: .navigation)
        .navigationTitle("Voix")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: voices.list?.selected) { old, _ in old != nil }
        .onChange(of: session.state == .idle) { voices.stop() }
        .onDisappear { voices.stop() }
    }
}

/// A press plays the voice. The button to choose it comes once it was heard.
private struct VoiceChoice: View {
    @Environment(Voices.self) private var voices
    let voice: AccountVoice

    var body: some View {
        let isChosen = voice.id == voices.list?.selected, isPlaying = voice.id == voices.playing
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Button { voices.listen(to: voice) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: isPlaying ? "waveform" : "play.fill")
                            .font(isPlaying ? .body.weight(.semibold) : .footnote)
                            .foregroundStyle(isPlaying ? Color.theirs : Color.ink)
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 40, height: 40)
                            .background(isPlaying ? Color.theirs.opacity(0.14) : Color.ink.opacity(0.07), in: .circle)
                        SettingsLabel(title: voice.name, detail: voice.detail)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(isPlaying ? "Arrête l'extrait" : "Écoute un extrait")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                if isChosen {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.yours)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if voice.id == voices.tried {
                    Button { Task { await voices.choose(voice) } } label: {
                        Text("Choisir")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.yours)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Color.yoursFill, in: .capsule)
                            .frame(minHeight: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choisir \(voice.name)")
                    .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
                }
            }
            .frame(minHeight: 48)
            if voices.hasFailed, voice.id == voices.tried {
                Text("Ton Mac n'a pas pu changer la voix. Réessaie.")
                    .font(.subheadline)
                    .foregroundStyle(Color.broken)
                    .padding(.leading, 54)
                    .padding(.bottom, 4)
                    .transition(.opacity)
            }
        }
        .scenePadding(.horizontal)
        .padding(.vertical, 5)
        .animation(.snappy(duration: 0.28), value: isChosen)
        .animation(.snappy(duration: 0.28), value: voices.tried)
        .animation(.smooth(duration: 0.3), value: voices.hasFailed)
        .animation(.smooth(duration: 0.25), value: isPlaying)
    }
}
