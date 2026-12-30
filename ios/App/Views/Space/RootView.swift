import SwiftUI

/// The whole app once paired.
struct RootView: View {
    // A change of the call must not build the whole space again: `CallEffects` follows it.
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var space: Space
    @FocusState private var writing: Bool

    init(store: ThreadStore) {
        _space = State(initialValue: Space(store: store))
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = SpaceLayout(
                size: CGSize(
                    width: geometry.size.width,
                    height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
                ),
                top: geometry.safeAreaInsets.top,
                bottom: geometry.safeAreaInsets.bottom
            )
            content(layout)
                .frame(width: layout.size.width, height: layout.size.height)
                .ignoresSafeArea()
        }
        .background(Color.ground.ignoresSafeArea())
        .background { CallEffects() }
        .environment(space)
        .task(id: scenePhase == .background) {
            if scenePhase != .background { await space.prepareThreads(of: store, during: session) }
        }
    }

    private func content(_ layout: SpaceLayout) -> some View {
        let inGallery = space.gallery != nil
        return ZStack {
            HomeView(layout: layout, writing: writing)
                .animation(Space.spring, value: layout.keyboard)
                .opacity(space.decisions == nil ? 1 - space.rise * 1.8 : 0)
                .scaleEffect(1 - space.rise * 0.05)
                .accessibilityHidden(space.rise > 0.5 || space.decisions != nil)
                // The flying threads go behind the words.
                .zIndex(space.dock == 0 && !space.coversOrb ? 1 : 0)
            if let stack = space.decisions {
                DecisionsView(stack: stack, layout: layout)
                    .transition(Departure(stack: stack, height: layout.size.height, reduceMotion: reduceMotion))
            }
            ThreadsSheet(layout: layout)
            if let draft = space.newThread {
                NewThreadView(draft: draft, layout: layout)
                    .transition(.opacity)
            }
            ModelPicker(layout: layout) {
                BottomArea(layout: layout, writing: $writing)
                    .opacity(inGallery ? 0 : 1)
            }
            if space.gallery != nil {
                GalleryView(layout: layout)
            }
            CallOrb(layout: layout)
            ProblemNote(layout: layout).zIndex(2)
        }
        .background { if writing { KeyboardPull(space: space) } }
        .contentShape(.rect)
        .gesture(SpaceDrag(space: space, layout: layout, session: session, writing: writing))
        // On a new thread, the same tap also chooses the project.
        .gesture(TapAway(space: space, area: writing ? layout.top + 52...layout.barTop(space.barHeight) : nil, isAlone: space.newThread == nil) {
            writing = false
        })
        .onChange(of: space.rise) { if writing { writing = false } }
    }
}

/// What follows from the call, and is not a view: it is alone to hear about each change.
private struct CallEffects: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(Space.self) private var space
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let inCall = session.state != .idle
        // During a call, the lock screen shows what waits.
        let follows = scenePhase != .background || inCall
        let isAlone = !inCall && store.status != .loading && !store.threads.contains(where: \.needsUser)
        Color.clear
            .task(id: follows ? store.retries : nil) {
                if follows { await store.follow() }
            }
            .onChange(of: store.destination) { _, link in
                guard let link else { return }
                store.destination = nil
                Task { await go(to: link) }
            }
            .onChange(of: space.recipient?.id) { _, id in store.shown = id }
            .task(id: settings.alertsPausedUntil) {
                guard let end = settings.alertsPausedUntil,
                      (try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))) != nil
                else { return }
                settings.alertsPausedUntil = nil
            }
            .onChange(of: isAlone) { withAnimation(Space.spring) { space.isAlone = isAlone } }
            .onChange(of: settings.keepsScreenOn && inCall) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .onChange(of: session.state) { _, state in
                // The companion also says which thread another iPhone's call talks about.
                if state == .connecting || state == .idle { store.clearFocus() }
                guard state == .idle else { return }
                if session.lastFailure?.isUnreachable == true { Task { await store.retry() } }
                if let text = session.takeWaitingText() { space.callText = text }
            }
            .onChange(of: store.focus) { _, focus in
                if let focus { session.captions.name(thread: focus.threadId) }
            }
            .sensoryFeedback(.impact(flexibility: .soft), trigger: space.rise < 0.5) { _, _ in settings.vibrates }
            .sensoryFeedback(.impact(weight: .heavy), trigger: session.cuts) { _, _ in settings.vibrates }
            .sensoryFeedback(.success, trigger: store.sentCount) { _, _ in settings.vibrates }
            .sensoryFeedback(trigger: session.state) { old, new in
                guard settings.vibrates else { return nil }
                return switch (old, new) {
                case (.live(muted: true), .live(muted: false)): .impact(weight: .medium)
                case (.live(muted: false), .live(muted: true)): .impact(flexibility: .rigid, intensity: 0.7)
                case (.connecting, .live): .success
                case (.live, .ending): .impact(flexibility: .soft, intensity: 0.9)
                default: nil
                }
            }
    }

    private func go(to link: ThreadLink) async {
        if let id = link.id, !store.waiting.contains(where: { $0.id == id }) {
            let thread = store.open(id)
            do {
                // The list has only the last ones.
                if thread.item == nil { try await thread.read() }
                space.open(thread)
            } catch CompanionError.unexpected(status: 404) {
                store.problem = "Ce thread n'existe plus."
            } catch {
                space.open(thread)
            }
            return
        }
        let stack = DecisionStack(store: store, first: link.id)
        space.openDecisions(stack)
        guard let ask = link.allows, let thread = stack.cards.first?.thread else { return }
        await Services.lockScreen.allow(ask, of: thread)
    }
}

/// The orb where it is now, and what a press on it does: it starts the call, then opens and
/// closes the microphone.
private struct CallOrb: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(Space.self) private var space
    @Environment(Voices.self) private var voices
    let layout: SpaceLayout

    var body: some View {
        let orb = layout.orb(dock: space.dock, isAlone: space.isAlone), docked = space.dock > 0.5
        let isHidden = space.gallery != nil && session.state == .idle
        // It is in the middle, with room for the threads around it.
        let isHome = space.dock == 0 && !layout.keyboard
        let around = settings.showsThreadsAround ? store.threads.filter(\.needsUser) + store.threads.filter { !$0.needsUser && $0.isAtWork } : []
        OrbView(
            mood: mood,
            matter: settings.orbMatter,
            character: settings.character,
            acting: session.acting || session.answerDue,
            cuts: session.cuts,
            threads: around.prefix(OrbMotion.places.count).map { OrbThread(id: $0.id, waits: $0.needsUser) },
            // The end of a pause of the alerts is written at its place.
            others: settings.alertsPausedUntil == nil ? max(0, around.count - OrbMotion.places.count) : 0,
            holdsThreads: !isHome,
            field: layout.keyboard ? field : nil,
            flight: space.flight,
            isHidden: isHidden,
            isCalm: settings.isCalm,
            vibrates: settings.vibrates,
            levels: { voices.playing == nil ? session.levels() : voices.levels() },
            onTap: { Task { await session.tap() } },
            onHold: { pressed in Task { await session.hold(pressed) } },
            onOpen: { space.open(store.open($0)) }
        )
        .onChange(of: store.focusedThread) { old, new in
            // The assistant sent something to this thread.
            guard let new, new.id != old?.id || new.state == .running && old?.state != .running else { return }
            space.flight = OrbFlight(thread: new.id, place: list, leaves: true, isUser: true)
        }
        .onChange(of: store.news) { _, thread in
            if let thread { space.flight = OrbFlight(thread: thread.id, place: list, leaves: false, isUser: false) }
        }
        .frame(width: orb.width * OrbView.margin, height: orb.width * OrbView.margin)
        .accessibilityElement()
        // The ball, without the place around it.
        .contentShape(.accessibility, .circle.scale(1 / OrbView.margin))
        .accessibilityLabel(label)
        .accessibilityValue(session.state.label ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { press() }
        .accessibilityAction(named: docked ? "Agrandir l'orbe" : "Voir les threads") {
            if docked { space.showOrb() } else { space.showThreads() }
        }
        .accessibilityActions {
            if isHome {
                ForEach(around) { thread in Button("Ouvrir \(thread.title)") { space.open(store.open(thread.id)) } }
            }
        }
        .position(x: orb.midX, y: orb.midY)
        .opacity(isHidden ? 0 : 1)
    }

    /// Where a thread without a knot is, seen from the orb: in the list, that waits below or behind it.
    private var list: SIMD2<Float> { space.dock > 0.5 ? SIMD2(-1.4, 1.6) : SIMD2(0, -2.2) }

    /// Where the text field is, seen from the orb.
    private var field: SIMD2<Float> { space.dock > 0.5 ? SIMD2(-3, 0.4) : SIMD2(0, -4) }

    private func press() {
        Task {
            if session.state.isLive { await session.toggleMute() } else { await session.start() }
        }
    }

    private var mood: OrbMood {
        switch session.state {
        // It speaks with the voice the user listens to in the settings.
        case .idle where voices.playing != nil: .microphoneClosed
        case .idle where store.isSearching: .searching(lost: false)
        case .idle: store.isLost || session.lastFailure != nil ? .failed : .rest
        case .authenticating, .paused, .ending: .rest
        case .connecting: .searching(lost: false)
        case .reconnecting: .searching(lost: true)
        case .live(muted: true): .microphoneClosed
        case .live(muted: false): .microphoneOpen
        }
    }

    private var label: String {
        switch session.state {
        case .live where session.captions.speaker == .assistant: "Couper la parole à T3"
        case .live(muted: true): "Ouvrir le micro"
        case .live(muted: false): "Fermer le micro"
        case .paused: "Reprendre l'appel"
        default: "Parler à T3"
        }
    }
}

/// What the last action could not do. It goes away by itself.
private struct ProblemNote: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let layout: SpaceLayout

    var body: some View {
        VStack {
            // A card says itself why its answer did not arrive.
            if let problem = store.problem, space.field != .decision {
                Text(problem)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: problem) {
                        AccessibilityNotification.Announcement(problem).post()
                        try? await Task.sleep(for: .seconds(4))
                        store.problem = nil
                    }
            }
            Spacer()
        }
        .padding(.top, layout.top + 8)
        .padding(.horizontal, SpaceLayout.edge)
        .animation(.snappy, value: store.problem)
    }
}
