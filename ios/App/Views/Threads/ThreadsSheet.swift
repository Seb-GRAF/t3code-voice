import SwiftUI

/// The threads, that rise over the orb: the list, and the open thread that slides over it.
struct ThreadsSheet: View {
    @Environment(Space.self) private var space
    let layout: SpaceLayout

    var body: some View {
        ZStack {
            ThreadsView(layout: layout)
                .offset(x: -space.depth * layout.size.width * 0.28)
                .overlay { Color.black.opacity(0.25 * space.depth).allowsHitTesting(false) }
                .accessibilityHidden(space.depth > 0.5)
            ZStack {
                if let thread = space.thread { ThreadView(thread: thread, layout: layout).transition(.identity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.ground)
            .modifier(SlideIn(animatableData: space.depth, distance: CGSize(width: layout.size.width, height: 0)) {
                space.shownDepth = $0
            })
            .accessibilityHidden(space.depth < 0.5)
            .accessibilityAction(.escape) { space.closeThread() }
        }
        .background(Color.ground)
        .clipShape(.rect(topLeadingRadius: 40, topTrailingRadius: 40, style: .continuous))
        .shadow(color: .black.opacity(0.7 * space.rise * (1 - space.rise)), radius: 30)
    }
}

private struct ThreadsView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let layout: SpaceLayout

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Threads")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                if case let .lost(message) = store.status {
                    Label(message, systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(Color.broken)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                }
                if let found = store.found {
                    results(found)
                } else {
                    sections(ThreadSections(store.threads, now: Date()))
                }
            }
            .animation(Space.spring, value: store.threads.map(\.id))
        }
        .contentMargins(.top, layout.top + 26, for: .scrollContent)
        .contentMargins(.bottom, layout.barBottom + space.barHeight + 24, for: .scrollContent)
        .contentMargins(.bottom, layout.barBottom + space.barHeight, for: .scrollIndicators)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 1 } action: { _, atTop in
            space.listIsAtTop = atTop
        }
        .overlay(alignment: .top) { top }
        .overlay {
            if store.status == .loading { ProgressView() }
        }
        .task(id: space.search) { await store.search(space.search) }
    }

    /// The handle to push the list away, over what scrolls under the clock.
    private var top: some View {
        Button(action: space.showOrb) {
            Capsule()
                .fill(Color.inkSoft.opacity(0.5))
                .frame(width: 38, height: 5)
                .frame(width: 120, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("Revenir à l'orbe")
        .padding(.top, layout.top - 16)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            VStack(spacing: 0) {
                Color.ground.frame(height: layout.top + 12)
                LinearGradient(colors: [.ground, .ground.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 24)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func sections(_ sections: ThreadSections) -> some View {
        section("À toi", sections.waiting)
        section("En cours", sections.running)
        ForEach(sections.days) { day in
            section(day.title, day.threads)
        }
        Color.clear.frame(height: 1).onAppear { Task { await store.loadOlder() } }
            .id(store.threads.count)
    }

    @ViewBuilder
    private func section(_ title: String, _ threads: [ThreadItem]) -> some View {
        if !threads.isEmpty {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.inkSoft)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            ForEach(threads) { row($0) }
        }
    }

    @ViewBuilder
    private func results(_ threads: [ThreadItem]) -> some View {
        if threads.isEmpty {
            Text("Aucun thread pour « \(space.search) ».")
                .foregroundStyle(Color.inkSoft)
                .padding(24)
        } else {
            ForEach(threads) { row($0) }
        }
    }

    private func row(_ thread: ThreadItem) -> some View {
        Button { space.open(store.open(thread.id)) } label: { ThreadRow(thread: thread) }
            .buttonStyle(.row)
            .contextMenu { ThreadActions(id: thread.id, state: thread.state) }
    }
}

/// What the user can do to a thread, in the list and in the thread.
struct ThreadActions: View {
    @Environment(ThreadStore.self) private var store
    let id: String
    let state: ThreadState

    var body: some View {
        if state == .running {
            Button("Arrêter l'agent", systemImage: "stop.fill") { Task { await store.stop(id) } }
        }
        Button("Ranger ce thread", systemImage: "checkmark") { Task { await store.settle(id) } }
    }
}
