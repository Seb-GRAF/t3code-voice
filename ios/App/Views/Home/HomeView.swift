import SwiftUI

/// Around the orb: without a call, what waits for the user; during one, what is said.
struct HomeView: View {
    @EnvironmentObject private var session: VoiceSessionController
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let layout: SpaceLayout
    /// Where the orb is, which this view leaves free.
    let orb: CGRect
    let writing: Bool
    @State private var showsSettings = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: orb.maxY + orb.height * 0.13)
            CallStatus()
            Group {
                if session.state == .idle {
                    Spacer(minLength: 20)
                    if !layout.keyboard { Waiting() }
                } else {
                    if let thread = store.focusedThread {
                        FocusCard(thread: thread)
                            .padding(.top, 18)
                            .transition(.scale(scale: 0.6, anchor: .top).combined(with: .opacity).combined(with: .offset(y: -50)))
                    }
                    CaptionsView(captions: session.captions)
                        .padding(.top, 4)
                }
            }
            // It would blur behind the glass of the settings.
            .opacity(showsSettings ? 0 : 1)
        }
        .padding(.bottom, layout.barBottom + space.barHeight + 18)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .overlay(alignment: .top) { header }
        .animation(Space.spring, value: session.state == .idle)
        .animation(Space.spring, value: store.focusedThread?.id)
        .animation(.smooth(duration: 0.3), value: showsSettings)
    }

    /// The settings leave the orb and its words in sight.
    private static let underOrb = PresentationDetent.fraction(0.46)

    private var header: some View {
        HStack {
            if let start = session.liveSince {
                Text(start, style: .timer)
                    .monospacedDigit()
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.inkSoft)
                    .accessibilityLabel("Durée de l'appel")
            }
            Spacer()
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
                .presentationBackgroundInteraction(.enabled(upThrough: Self.underOrb))
        }
        .onChange(of: space.rise > 0.5) { showsSettings = false }
    }
}

/// One short line under the orb: what it does, or what a press on it will do.
private struct CallStatus: View {
    @EnvironmentObject private var session: VoiceSessionController
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 6) {
            Text(text)
                .font(.body.weight(.medium))
                .foregroundStyle(color)
                .contentTransition(.opacity)
                .animation(.smooth(duration: 0.3), value: text)
            if session.state == .idle, let failure = session.lastFailure {
                Text(failure.message)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
        }
        .frame(maxWidth: .infinity)
        // The orb says it already.
        .accessibilityHidden(session.lastFailure == nil)
    }

    private var text: String {
        if session.state.isLive, session.acting || session.answerDue { return "Je m'en occupe" }
        return switch session.state {
        case .idle where session.lastFailure != nil: "Appel interrompu"
        case .idle: settings.microphone == .hold ? "Touche pour appeler" : "Touche pour parler"
        case .authenticating: "Face ID"
        case .live(muted: true): settings.microphone == .hold ? "Maintiens pour parler" : "Micro fermé, touche pour parler"
        case .live(muted: false): "Micro ouvert"
        case .connecting, .reconnecting, .ending: session.state.label ?? ""
        }
    }

    private var color: Color {
        if session.state.isLive, session.acting || session.answerDue { return .theirs }
        return switch session.state {
        case .live(muted: false): session.captions.last?.speaker == .assistant ? .inkSoft : .yours
        case .idle where session.lastFailure != nil: .ink
        default: .inkSoft
        }
    }
}

/// What waits for the user, to open it without going through the list, and the way to the list.
private struct Waiting: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space

    var body: some View {
        let waiting = store.threads.filter(\.state.waitsForUser)
        let running = store.threads.count { $0.state == .running }
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                ForEach([2, 1, 0], id: \.self) { count in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(waiting.prefix(count)) { thread in
                            Button { space.open(store.open(thread.id)) } label: { ThreadRow(thread: thread) }
                                .buttonStyle(.row)
                        }
                    }
                }
            }
            Button(action: space.showThreads) {
                HStack(spacing: 14) {
                    summary(waiting: waiting.count, running: running)
                    Spacer()
                    Image(systemName: "chevron.up").foregroundStyle(Color.inkSoft)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 24)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.row)
            .accessibilityHint("Ouvre la liste des threads")
        }
        .transition(.opacity.combined(with: .offset(y: 30)))
    }

    @ViewBuilder
    private func summary(waiting: Int, running: Int) -> some View {
        switch store.status {
        case .loading:
            Text("Je regarde tes threads…").foregroundStyle(Color.inkSoft)
        case let .lost(message) where store.threads.isEmpty:
            Text(message).foregroundStyle(Color.broken)
        default:
            if waiting > 0 { Text("\(waiting) pour toi").foregroundStyle(Color.yours) }
            if running > 0 { Text("\(running) en cours").foregroundStyle(Color.theirs) }
            if waiting + running == 0 { Text("Tous les threads").foregroundStyle(Color.ink) }
        }
    }
}

/// The thread the assistant talks about.
private struct FocusCard: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let thread: ThreadItem

    var body: some View {
        Button { space.open(store.open(thread.id)) } label: {
            HStack(spacing: 14) {
                Knot(id: thread.id, state: thread.state).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(thread.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(2)
                    Text(thread.state.label)
                        .font(.footnote)
                        .foregroundStyle(thread.state.waitsForUser ? Color.yours : Color.inkSoft)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, SpaceLayout.edge)
        .id(thread.id)
    }
}
