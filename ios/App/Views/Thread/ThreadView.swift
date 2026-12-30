import SwiftUI

/// One thread as a conversation, under its name.
struct ThreadView: View {
    @Environment(Space.self) private var space
    let thread: OpenThread
    let layout: SpaceLayout
    /// The height of the bar at the bottom.
    let bar: CGFloat
    /// How many of the last rows are there.
    let rows: Int
    /// What the header takes under the clock.
    fileprivate static let top: CGFloat = 74

    var body: some View {
        ConversationView(thread: thread, layout: layout, bar: bar, rows: rows)
            .goesUnder(top: layout.top + Self.top, bottom: layout.barBottom + bar) { header }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: space.closeThread) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(Color.ink)
                    if let parent = thread.parent {
                        Knot(id: parent.id, state: parent.item?.state ?? .idle).frame(width: 24, height: 24)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.capsule)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel(thread.parent?.item.map { "Revenir à \($0.title)" } ?? "Threads")
            HStack(spacing: 10) {
                Knot(id: thread.id, state: thread.item?.state ?? .idle).frame(width: 24, height: 24)
                title
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .capsule)
            .overlay(alignment: .leading) {
                if let parent = thread.parent {
                    // From the knot in the button to this one.
                    Tie(start: Knot.silk(of: parent.id, size: 24, toward: CGVector(dx: 1, dy: 0)),
                        end: Knot.silk(of: thread.id, size: 24, toward: CGVector(dx: -1, dy: 0)))
                        .stroke(Color.strand, lineWidth: 1.9)
                        .frame(width: 60)
                        .offset(x: -34)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if thread.parent == nil {
                Menu {
                    ThreadActions(id: thread.id, state: thread.item?.state ?? .idle)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Actions du thread")
            }
        }
        .padding(.horizontal, SpaceLayout.edge)
        .padding(.top, layout.top + 4)
    }

    @ViewBuilder
    private var title: some View {
        let title = Text(thread.item?.title ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
        if thread.parent != nil, let item = thread.item {
            VStack(alignment: .leading, spacing: 1) {
                title
                SubagentFacts(model: item.model, state: item.state, startedAt: thread.startedAt)
                    .font(.caption)
                    .foregroundStyle(Color.inkSoft)
            }
            .lineLimit(1)
        } else {
            // A long title takes the line of the project.
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 1) {
                    title
                    Text(thread.item?.project?.title ?? "").font(.caption).foregroundStyle(Color.inkSoft)
                }
                .lineLimit(1)
                title.lineLimit(2).lineSpacing(-1)
            }
        }
    }
}

/// The strand between two knots side by side, that hangs a little.
private struct Tie: Shape {
    /// From the middle of each knot, at the sides, to its silk.
    let start: CGFloat
    let end: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: start, y: rect.midY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - end, y: rect.midY), control: CGPoint(x: rect.midX, y: rect.midY + 12))
        return path
    }
}

private struct ConversationView: View {
    @Environment(Space.self) private var space
    let thread: OpenThread
    let layout: SpaceLayout
    let bar: CGFloat
    let rows: Int
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true
    /// Until the user scrolls away, what arrives stays in view.
    @State private var followsEnd = true
    @State private var isStill = true
    @State private var showsWork = true

    var body: some View {
        let isLoading = thread.status == .loading
        ZStack {
            if isLoading { LateSpinner() } else { conversation.transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: isLoading)
    }

    private var conversation: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if thread.older != nil, rows == .max {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        // Only while nothing moves: the scroll view ignores a new position until then.
                        .task(id: isStill) { if isStill { await thread.loadOlder() } }
                }
                ForEach(thread.messages.flatMap(\.rows).suffix(rows)) { row in
                    if row.message.id == task?.id {
                        TaskView(text: row.message.text.source)
                    } else {
                        MessageRowView(row: row, threadId: thread.id, onPicture: show).padding(.top, row.index == 0 ? 26 : 14)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        ForEach(thread.outgoing) { OutgoingView(message: $0) }
                        if case let .lost(message) = thread.status {
                            Label(message, systemImage: "wifi.slash").font(.subheadline).foregroundStyle(Color.broken)
                        }
                    }
                    .padding(.top, 26)
                    work.modifier(SmoothHeight())
                    Group {
                        if let error = thread.item?.error, thread.item?.state == .failed { FailureView(error: error) }
                        RequestView(thread: thread)
                    }
                    .padding(.top, 26)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
            // The anchor does not follow a conversation that becomes longer than the screen.
            .frame(minHeight: layout.barTop(bar) - layout.top - ThreadView.top, alignment: .top)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(followsEnd ? .bottom : .top, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 60
        } action: { _, atEnd in
            isAtEnd = atEnd
        }
        .onScrollGeometryChange(for: Above.self) { [first = thread.messages.first?.id] geometry in
            Above(first: first, height: geometry.contentSize.height, offset: geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { old, new in
            // Older messages came above what the user reads, which must stay where it is.
            if new.first != old.first, !followsEnd { position.scrollTo(y: new.offset + new.height - old.height) }
        }
        .overlay(alignment: .bottomTrailing) { toBottom.animation(Space.spring, value: isAtEnd) }
        .onScrollPhaseChange { old, new in
            isStill = new == .idle
            if new == .interacting { followsEnd = false } else if new == .idle, old != .animating { followsEnd = isAtEnd }
        }
        .onChange(of: thread.outgoing.count) { old, new in
            guard new > old else { return }
            followsEnd = true
            withAnimation(Space.spring) { position.scrollTo(edge: .bottom) }
        }
    }

    /// The first message of a subagent does not come from the user.
    private var task: ThreadMessage? {
        thread.parent == nil || thread.older != nil ? nil : thread.messages.first { $0.role == .user }
    }

    /// What the agent does now, and the subagents at work for it.
    private var work: some View {
        let item = thread.item, hasSubagents = item?.agents.isEmpty == false
        return VStack(alignment: .leading, spacing: 4) {
            if thread.isRunning || hasSubagents {
                Group {
                    if thread.isRunning {
                        DoingView(id: thread.id, doing: thread.doing)
                    } else {
                        HStack(spacing: 12) {
                            Knot(id: thread.id, state: item?.state ?? .idle).frame(width: 22, height: 22)
                            Text("Ses sous-agents travaillent").font(.subheadline.weight(.medium)).foregroundStyle(Color.theirs)
                        }
                    }
                }
                .background(alignment: .leading) {
                    if hasSubagents {
                        VStack(spacing: 0) {
                            Color.clear
                            Color.strand
                                .padding(.top, Knot.silk(of: thread.id, size: 22, toward: CGVector(dx: 0, dy: 1)))
                                .padding(.bottom, -4)
                        }
                        .frame(width: 1.9)
                        .padding(.leading, 10)
                    }
                }
                .padding(.top, 26)
            }
            if let item, hasSubagents { SubagentTree(thread: item, isInList: false) { followsEnd = false } }
        }
        .animation(Space.spring, value: item?.agents)
        .onScrollVisibilityChange(threshold: 0.01) { showsWork = $0 }
    }

    private struct Above: Equatable {
        let first: String?
        let height: CGFloat
        let offset: CGFloat
    }

    @ViewBuilder
    private var toBottom: some View {
        if !isAtEnd, rows == .max {
            Button("Aller à la fin", systemImage: "arrow.down") {
                followsEnd = true
                withAnimation(Space.spring) { position.scrollTo(edge: .bottom) }
            }
            .labelStyle(ToBottomLabelStyle(subagents: showsWork ? [] : thread.item?.agentRows.map(\.agent) ?? []))
            .accessibilityLabel("Aller à la fin")
            // It also stands on a white picture.
            .glassEffect(.regular.tint(.ground.opacity(0.6)).interactive(), in: .capsule)
            .glassEffectTransition(.materialize)
            .padding(.trailing, SpaceLayout.edge + 4)
            .padding(.bottom, 14)
        }
    }

    private func show(_ picture: Picture, from frame: CGRect) {
        withAnimation(Space.spring) {
            space.gallery = Gallery(pictures: thread.pictures, current: picture.source, origin: frame)
        }
    }
}

/// Its height changes step by step: at once, all the text above it would jump.
private struct SmoothHeight: ViewModifier {
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                withAnimation(height == nil ? nil : Space.spring) { height = new }
            }
            .frame(height: height, alignment: .top)
    }
}

/// The subagents at work are at the end of the thread: away from it, their knots are next to the arrow.
private struct ToBottomLabelStyle: LabelStyle {
    let subagents: [Subagent]

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            ForEach(subagents.prefix(3)) { Knot(id: $0.id, state: $0.state).frame(width: 20, height: 20) }
            configuration.icon.font(.body.weight(.semibold)).foregroundStyle(Color.ink)
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.capsule)
    }
}

/// Shows only when the answer takes long: otherwise it would flash.
private struct LateSpinner: View {
    @State private var isLate = false

    var body: some View {
        ProgressView().opacity(isLate ? 1 : 0).task {
            try? await Task.sleep(for: .seconds(0.5))
            isLate = true
        }
    }
}

/// What a subagent has to do, as the one that started it wrote it: often a long text.
private struct TaskView: View {
    let text: String
    @State private var isWhole = false

    var body: some View {
        Button { isWhole.toggle() } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sa consigne").font(.footnote.weight(.semibold)).foregroundStyle(Color.theirs)
                Text(text).font(.subheadline).foregroundStyle(Color.ink).lineLimit(isWhole ? nil : 5)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(Color.theirs.opacity(0.1), in: .rect(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 26)
        .animation(Space.spring, value: isWhole)
    }
}

/// What the agent does now. Between two steps it says "Travaille" for an instant: too short to read.
private struct DoingView: View {
    let id: String
    let doing: String?
    @State private var shown: String?

    var body: some View {
        HStack(spacing: 12) {
            Knot(id: id, state: .running).frame(width: 22, height: 22)
            Text(shown ?? doing ?? "Travaille")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.theirs)
                .contentTransition(.opacity)
        }
        .task(id: doing) {
            if doing == nil || doing == "Travaille" { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { shown = doing }
        }
    }
}

private struct FailureView: View {
    let error: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("L'agent s'est arrêté").font(.subheadline.weight(.semibold)).foregroundStyle(Color.broken)
            Text(error).font(.subheadline).foregroundStyle(Color.inkSoft)
        }
    }
}
