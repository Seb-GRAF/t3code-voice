import SwiftUI

/// Around the orb: what waits for the user, and during a call what is said.
struct HomeView: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(Space.self) private var space
    let layout: SpaceLayout
    let writing: Bool
    @State private var showsSettings = false
    /// The words of the call need the place of the threads that wait.
    @State private var isFull = false

    var body: some View {
        let speaks = !session.captions.isEmpty
        // The orb is there, whatever its dock: this view leaves its place free.
        let orb = layout.orb(dock: 0, isAlone: space.isAlone)
        VStack(spacing: 0) {
            Color.clear.frame(height: orb.maxY + orb.height * 0.13)
            CallStatus()
                // A long text in the field needs its place.
                .opacity(layout.barTop(space.barHeight) - orb.maxY < orb.height * 0.13 + 30 ? 0 : 1)
            Group {
                if speaks {
                    CaptionsView(captions: session.captions, isFull: $isFull).transition(.wound)
                } else {
                    Spacer(minLength: 20)
                }
                if !layout.keyboard { Waiting(showsThreads: !isFull) }
            }
            // It would blur behind the glass of the settings.
            .opacity(showsSettings ? 0 : 1)
        }
        .padding(.bottom, layout.barBottom + space.barHeight + 18)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .overlay(alignment: .top) { header }
        .animation(Space.spring, value: speaks)
        .animation(Space.spring, value: isFull)
        .onChange(of: speaks) { isFull = false }
        .animation(.smooth(duration: 0.3), value: showsSettings)
    }

    /// The settings leave the orb and its words in sight.
    private static let underOrb = PresentationDetent.fraction(0.46)

    private var header: some View {
        HStack {
            CallClock()
            AlertPauseButton().frame(maxWidth: .infinity, alignment: .leading)
            Button { showsSettings.toggle() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Réglages")
        }
        .padding(.horizontal, SpaceLayout.edge)
        .padding(.top, layout.top + 4)
        .sheet(isPresented: $showsSettings) {
            SettingsView()
                .presentationDetents([Self.underOrb, .large])
                // The orb stays in sight while the user looks for its settings.
                .presentationContentInteraction(.scrolls)
                .presentationBackgroundInteraction(.enabled(upThrough: Self.underOrb))
        }
        .onChange(of: space.rise > 0.5) { showsSettings = false }
    }
}

/// How long the call lasts, whether the microphone is open, and where the voice comes out.
private struct CallClock: View {
    @Environment(VoiceSessionController.self) private var session

    var body: some View {
        ZStack {
            if let start = session.liveSince { clock(from: start).transition(.blurReplace) }
        }
        .animation(Space.spring, value: session.liveSince)
    }

    private func clock(from start: Date) -> some View {
        let isOpen = session.state == .live(muted: false), isPaused = session.state.isPaused
        return HStack(spacing: 9) {
            Image(systemName: isPaused ? "pause.fill" : isOpen ? "mic.fill" : "mic.slash.fill")
                .foregroundStyle(isOpen ? Color.yours : .inkSoft)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18)
                .accessibilityLabel(isPaused ? "En pause" : isOpen ? "Micro ouvert" : "Micro fermé")
            Text(start, style: .timer)
                .monospacedDigit()
                .foregroundStyle(Color.ink)
                .accessibilityLabel("Durée de l'appel")
            Image(systemName: output.symbol)
                .foregroundStyle(Color.inkSoft)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20)
                .accessibilityLabel(output.name)
        }
        .font(.subheadline.weight(.medium))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 15)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy(duration: 0.3), value: isOpen)
        .accessibilityElement(children: .combine)
    }

    private var output: AudioOutput { session.speaker ? .speaker : session.output }
}

private extension AudioOutput {
    var symbol: String {
        switch self {
        case .iPhone: "iphone"
        case .speaker: "speaker.wave.2.fill"
        case .airPods: "airpods.pro"
        case .headset: "headphones"
        }
    }

    var name: String {
        switch self {
        case .iPhone: "Son sur l'iPhone"
        case .speaker: "Son sur le haut-parleur"
        case .airPods: "Son sur les AirPods"
        case .headset: "Son sur le casque"
        }
    }
}

/// One short line under the orb: what it does, or what a press on it will do.
private struct CallStatus: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Text(text)
                    .font(.body.weight(.medium))
                    .foregroundStyle(color)
                    .id(text)
                    .transition(.blurReplace)
            }
            .animation(.smooth(duration: 0.3), value: text)
            if let problem {
                Text(problem)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .transition(.opacity)
            }
            if isLost {
                Button("Réessayer") { Task { await store.retry() } }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 48)
                    .contentShape(.capsule)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.top, 12)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Space.spring, value: isLost)
        // The orb says it already.
        .accessibilityHidden(problem == nil)
    }

    private var isLost: Bool { session.state == .idle && store.isLost && !store.isSearching }

    private var problem: String? {
        guard session.state == .idle, !store.isSearching else { return nil }
        if case let .lost(message) = store.status { return "\(message) Je réessaie tout seul." }
        return session.lastFailure?.message
    }

    private var text: String {
        if session.state.isLive, session.acting || session.answerDue { return "Je m'en occupe" }
        return switch session.state {
        case .idle where store.isSearching: "Je cherche ton Mac…"
        case .idle where store.isLost: "Pas de nouvelles de ton Mac"
        case .idle where session.lastFailure != nil: "Appel interrompu"
        case .idle: settings.microphone == .hold ? "Touche pour appeler" : "Touche pour parler"
        case .authenticating: "Face ID"
        case .live(muted: true) where settings.microphone == .hold: "Maintiens pour parler"
        case .live where session.captions.speaker == .assistant: "Touche pour couper"
        case .live(muted: true): "Micro fermé, touche pour parler"
        case .live(muted: false): "Je t'écoute"
        case .paused: "En pause, touche pour reprendre"
        case .connecting, .reconnecting, .ending: session.state.label ?? ""
        }
    }

    private var color: Color {
        if session.state.isLive, session.acting || session.answerDue { return .theirs }
        return switch session.state {
        case .live(muted: false), .paused: .yours
        case .idle where problem != nil: .ink
        default: .inkSoft
        }
    }
}

/// What waits for the user, to open it without going through the list, and the way to the list.
private struct Waiting: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let showsThreads: Bool

    var body: some View {
        let waiting = store.threads.filter(\.needsUser)
        let running = store.threads.count { !$0.needsUser && $0.isAtWork }
        let unsent = store.waitingMessages
        VStack(alignment: .leading, spacing: 0) {
            // The words of the call already lead to the threads they name.
            let named = session.captions.named, rows = showsThreads ? waiting.filter { !named.contains($0.id) } : []
            ViewThatFits(in: .vertical) {
                ForEach([3, 2, 1, 0], id: \.self) { count in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows.prefix(count)) { thread in
                            Button { space.open(store.open(thread.id)) } label: { ThreadRow(thread: thread) }
                                .buttonStyle(.row)
                        }
                    }
                }
            }
            // A row that fades out would still take a touch meant for the words.
            .allowsHitTesting(showsThreads)
            if !store.isLost || !store.threads.isEmpty || unsent > 0 {
                HStack(spacing: 0) {
                    if !waiting.isEmpty { DecisionsButton().padding(.leading, SpaceLayout.edge) }
                    Button(action: space.showThreads) {
                        HStack(spacing: 14) {
                            if store.threads.isEmpty, store.status == .loading {
                                Text("Je regarde tes threads…").foregroundStyle(Color.inkSoft)
                            } else if waiting.isEmpty, running == 0, unsent == 0 {
                                Text("Rien ne t'attend").foregroundStyle(Color.inkSoft)
                            }
                            if unsent > 0 {
                                Text(unsent == 1 ? "1 pas parti" : "\(unsent) pas partis").foregroundStyle(Color.broken)
                            }
                            if running > 0 { Text("\(running) en cours").foregroundStyle(Color.theirs) }
                            Spacer()
                            Image(systemName: "chevron.up").foregroundStyle(Color.inkSoft)
                        }
                        .padding(.leading, waiting.isEmpty ? 24 : 14)
                        .padding(.trailing, 24)
                        .frame(minHeight: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.row)
                    .accessibilityHint("Ouvre la liste des threads")
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .transition(.opacity.combined(with: .offset(y: 30)))
    }
}

private extension AnyTransition {
    /// The ball winds the words in when the call is over.
    static var wound: AnyTransition {
        .asymmetric(
            insertion: .opacity,
            removal: .scale(scale: 0.12, anchor: UnitPoint(x: 0.5, y: -0.45)).combined(with: .opacity)
        )
    }
}
