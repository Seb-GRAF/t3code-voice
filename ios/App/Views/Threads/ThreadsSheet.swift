import SwiftUI

/// The threads, that rise over the orb: the list, and the open thread that slides over it.
struct ThreadsSheet: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    @Environment(\.pictures) private var pictures
    let layout: SpaceLayout

    var body: some View {
        Sheet(
            space: space,
            layout: layout,
            list: AnyView(ThreadsView().environment(store).environment(space)),
            page: { thread, bar in
                AnyView(
                    ThreadPageView(thread: thread, layout: space.layout, bar: bar)
                        .environment(store).environment(space).environment(\.pictures, pictures)
                )
            }
        )
    }
}

/// The page of one thread. It can be there before the user opens it.
private struct ThreadPageView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let thread: OpenThread
    /// The place it has and the height of the bar at the bottom, before the thread opens.
    let layout: SpaceLayout
    let bar: CGFloat
    /// These last rows fill the screen. Before the user opens the page, they come one after the other,
    /// so that no frame is late. The rest comes once the page is in its place.
    private static let screen = 12
    @State private var rows = 0

    var body: some View {
        let isOpen = space.thread === thread, isLoading = thread.status == .loading
        ThreadView(
            thread: thread,
            layout: isOpen ? space.layout : layout,
            bar: isOpen ? space.barHeight : bar,
            rows: rows
        )
        .task(id: isOpen && space.showsThread) {
            if isOpen, space.showsThread { await thread.follow() }
        }
        .task(id: [isLoading, isOpen]) {
            if isOpen { rows = max(rows, Self.screen) }
            guard !isLoading else { return }
            while rows < Self.screen, !Task.isCancelled {
                rows += 1
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard isOpen, (try? await Task.sleep(for: .seconds(0.7))) != nil else { return }
            rows = .max
        }
        .accessibilityAction(.escape) { space.closeThread() }
        .onChange(of: thread.isTakenBack) {
            guard isOpen, space.showsThread, let draft = store.newThread else { return }
            space.closeThread()
            space.writeThread(in: draft.project)
        }
    }
}

private struct ThreadsView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space

    var body: some View {
        let layout = space.layout
        return ScrollView {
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
                    unlisted
                    sections(ThreadSections(store.threads, now: Date()))
                }
            }
            .animation(Space.spring, value: store.threads.map { [$0.id] + $0.agents.map(\.id) })
            .animation(Space.spring, value: store.unlisted.map(\.id))
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .goesUnder(top: layout.top + 4, bottom: layout.barBottom + space.barHeight) { handle }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 1 } action: { _, atTop in
            space.listIsAtTop = atTop
        }
        .overlay {
            if store.status == .loading { ProgressView() }
        }
        .onScrollPhaseChange { _, phase in space.listScrolls = phase != .idle }
        .task(id: space.search) { await store.search(space.search) }
    }

    /// To push the list away.
    private var handle: some View {
        Button(action: space.showOrb) {
            Capsule()
                .fill(Color.inkSoft.opacity(0.5))
                .frame(width: 38, height: 5)
                .frame(width: 120, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("Revenir à l'orbe")
        .padding(.top, space.layout.top - 16)
    }

    /// They leave once the Mac answers. Nothing else shows where they are.
    @ViewBuilder
    private var unlisted: some View {
        let threads = store.unlisted
        if !threads.isEmpty {
            // Apart from the lazy stack, which would keep this row for the thread once the list has it.
            VStack(alignment: .leading, spacing: 0) {
                title("Pas encore parti")
                ForEach(threads) { thread in
                    Button { space.open(thread) } label: { UnlistedRow(thread: thread) }.buttonStyle(.row)
                }
            }
        }
    }

    @ViewBuilder
    private func sections(_ sections: ThreadSections) -> some View {
        section("À toi", sections.waiting) {
            if store.waiting.count > 1 {
                Button("Tout régler") { space.openDecisions(DecisionStack(store: store)) }
                    .foregroundStyle(Color.yours)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
        }
        section("En cours", sections.running)
        ForEach(sections.days) { day in
            section(day.title, day.threads)
        }
        Color.clear.frame(height: 1).onAppear { Task { await store.loadOlder() } }
            .id(store.threads.count)
    }

    @ViewBuilder
    private func section(
        _ title: String,
        _ threads: [ThreadItem],
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        if !threads.isEmpty {
            self.title(title, action: action)
            ForEach(threads) { row($0) }
        }
    }

    private func title(_ title: String, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 0) {
            Text(title).foregroundStyle(Color.inkSoft).accessibilityAddTraits(.isHeader)
            Spacer()
            action().padding(.vertical, -12)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 2)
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
        VStack(spacing: 0) {
            Button { space.open(store.open(thread.id)) } label: { ThreadRow(thread: thread) }
                .buttonStyle(.row)
                .contextMenu { ThreadActions(id: thread.id, state: thread.state) }
                .background(alignment: .topLeading) {
                    if !thread.agents.isEmpty {
                        // From its knot down to its subagents.
                        Color.strand
                            .frame(width: 1.9)
                            .padding(.leading, 39)
                            .padding(.top, 30 + Knot.silk(of: thread.id, size: 32, toward: CGVector(dx: 0, dy: 1)))
                    }
                }
            if !thread.agents.isEmpty {
                SubagentTree(thread: thread, isInList: true)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
            }
        }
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
