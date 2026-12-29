import SwiftUI

/// The whole app once paired.
struct RootView: View {
    @EnvironmentObject private var session: VoiceSessionController
    @Environment(ThreadStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var space = Space()
    @FocusState private var writing: Bool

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
        .environment(space)
        .task(id: scenePhase == .background) {
            if scenePhase != .background { await store.follow() }
        }
        .onChange(of: session.state) { _, state in
            // The companion also says which thread another iPhone's call talks about.
            if state == .connecting || state == .idle { store.clearFocus() }
            guard state == .idle else { return }
            if let text = session.takeWaitingText() { space.callText = text }
        }
    }

    private func content(_ layout: SpaceLayout) -> some View {
        let inCall = session.state != .idle
        let inGallery = space.gallery != nil
        let orb = layout.orb(dock: space.dock, inCall: inCall)
        return ZStack {
            HomeView(layout: layout, orb: layout.orb(dock: 0, inCall: inCall), writing: writing)
                .animation(Space.spring, value: layout.keyboard)
                .opacity(1 - space.rise * 1.8)
                .scaleEffect(1 - space.rise * 0.05)
                .accessibilityHidden(space.rise > 0.5)
                // The flying threads go behind the words.
                .zIndex(space.dock == 0 ? 1 : 0)
            ThreadsSheet(layout: layout)
                .modifier(SlideIn(animatableData: space.rise, distance: CGSize(width: 0, height: layout.size.height)) {
                    space.shownRise = $0
                })
                .accessibilityHidden(space.rise < 0.5)
            if let draft = space.newThread {
                NewThreadView(draft: draft, layout: layout)
                    .transition(.opacity)
            }
            if space.choosesModel {
                Color.ground.opacity(0.7)
                    .onTapGesture { space.choosesModel = false }
                    .accessibilityLabel("Fermer")
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)
            }
            BottomArea(layout: layout, writing: $writing)
                .opacity(inGallery ? 0 : 1)
            if space.gallery != nil {
                GalleryView(layout: layout)
            }
            CallOrb(orb: orb, isHidden: inGallery && !inCall)
            ProblemNote(layout: layout).zIndex(2)
        }
        .background { if writing { KeyboardPull() } }
        .contentShape(.rect)
        .gesture(SpaceDrag(space: space, layout: layout, orb: orb, isHeld: session.isHeld, writing: writing))
        // On a new thread, the same tap also chooses the project.
        .gesture(TapAway(area: writing ? layout.top + 52...layout.barTop(space.barHeight) : nil, isAlone: space.newThread == nil) {
            writing = false
        })
        .onChange(of: space.rise) { if writing { writing = false } }
        // There is no place for both.
        .onChange(of: writing) { if writing { space.choosesModel = false } }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: space.rise < 0.5)
        .sensoryFeedback(trigger: session.state) { old, new in
            switch (old, new) {
            case (.live(muted: true), .live(muted: false)): .impact(weight: .medium)
            case (.live(muted: false), .live(muted: true)): .impact(flexibility: .rigid, intensity: 0.7)
            case (.connecting, .live): .success
            default: nil
            }
        }
    }
}

/// The orb where it is now, and what a press on it does: it starts the call, then opens and
/// closes the microphone.
private struct CallOrb: View {
    @EnvironmentObject private var session: VoiceSessionController
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let orb: CGRect
    let isHidden: Bool

    var body: some View {
        let docked = space.dock > 0.5
        OrbView(
            mood: mood,
            acting: session.acting || session.answerDue,
            waiting: store.threads.count { $0.state.waitsForUser },
            running: store.threads.count { $0.state == .running },
            flight: space.flight,
            isHidden: isHidden,
            levels: { session.levels() },
            onTap: { Task { await session.tap() } },
            onHold: { pressed in Task { await session.hold(pressed) } }
        )
        .frame(width: orb.width * OrbView.margin, height: orb.width * OrbView.margin)
        .position(x: orb.midX, y: orb.midY)
        .opacity(isHidden ? 0 : 1)
        .onChange(of: store.focusedThread) { old, new in
            // The assistant sent something to this thread.
            guard let new, new.id != old?.id || new.state == .running && old?.state != .running else { return }
            space.flight = OrbFlight(place: place(of: new), leaves: true, isUser: true)
        }
        .onChange(of: store.news) { _, thread in
            if let thread { space.flight = OrbFlight(place: place(of: thread), leaves: false, isUser: false) }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(session.state.label ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { press() }
        .accessibilityAction(named: docked ? "Agrandir l'orbe" : "Voir les threads") {
            if docked { space.showOrb() } else { space.showThreads() }
        }
    }

    /// Where a thread is, seen from the orb: its card under the orb, or the list, that waits below.
    private func place(of thread: ThreadItem) -> SIMD2<Float> {
        if space.dock > 0.5 { return SIMD2(-1.4, 1.6) }
        return thread.id == store.focusedThread?.id ? SIMD2(-1.15, -1.75) : SIMD2(0, -2.2)
    }

    private func press() {
        Task {
            if session.state.isLive { await session.toggleMute() } else { await session.start() }
        }
    }

    private var mood: OrbMood {
        switch session.state {
        case .idle: session.lastFailure == nil ? .rest : .failed
        case .authenticating, .ending: .rest
        case .connecting: .searching(lost: false)
        case .reconnecting: .searching(lost: true)
        case .live(muted: true): .microphoneClosed
        case .live(muted: false): .microphoneOpen
        }
    }

    private var label: String {
        switch session.state {
        case .live(muted: true): "Ouvrir le micro"
        case .live(muted: false): "Fermer le micro"
        default: "Parler à T3"
        }
    }
}

/// What the last action could not do. It goes away by itself.
private struct ProblemNote: View {
    @Environment(ThreadStore.self) private var store
    let layout: SpaceLayout

    var body: some View {
        VStack {
            if let problem = store.problem {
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
