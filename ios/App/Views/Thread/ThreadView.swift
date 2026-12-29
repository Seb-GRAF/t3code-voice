import SwiftUI

/// One thread as a conversation, under its name.
struct ThreadView: View {
    @Environment(Space.self) private var space
    let thread: OpenThread
    let layout: SpaceLayout

    var body: some View {
        ConversationView(thread: thread, layout: layout)
            .id(thread.id)
            .transition(.identity)
            .overlay(alignment: .top) { header }
            .task(id: space.showsThread ? thread.id : nil) {
                if space.showsThread { await thread.follow() }
            }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button("Threads", systemImage: "chevron.left", action: space.closeThread)
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
            HStack(spacing: 10) {
                Knot(id: thread.id, state: thread.item?.state ?? .idle).frame(width: 24, height: 24)
                title
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Menu {
                ThreadActions(id: thread.id, state: thread.item?.state ?? .idle)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.circle)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Actions du thread")
        }
        .padding(.horizontal, SpaceLayout.edge)
        .padding(.top, layout.top + 4)
        .background(alignment: .top) {
            VStack(spacing: 0) {
                Color.ground.frame(height: layout.top + 44)
                LinearGradient(colors: [.ground, .ground.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 32)
            }
        }
    }

    /// A long title takes the line of the project.
    private var title: some View {
        let title = Text(thread.item?.title ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
        return ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 1) {
                title
                Text(thread.item?.project?.title ?? "").font(.caption).foregroundStyle(Color.inkSoft)
            }
            .lineLimit(1)
            title.lineLimit(2).lineSpacing(-1)
        }
    }
}

private struct ConversationView: View {
    @Environment(Space.self) private var space
    let thread: OpenThread
    let layout: SpaceLayout
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true
    /// Until the user scrolls away, what arrives stays in view.
    @State private var followsEnd = true
    @State private var isStill = true
    /// How many of the last rows are there. They come one per frame, so that no frame of the slide
    /// is late, and show once they fill the screen.
    @State private var count = 0
    @State private var isReady = false
    /// What the header takes under the clock.
    private static let top: CGFloat = 74

    var body: some View {
        ZStack {
            if count > 0 { conversation.opacity(isReady ? 1 : 0) }
            if thread.status == .loading { LateSpinner() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: isReady)
        .task(id: thread.status == .loading) {
            guard thread.status != .loading else { return }
            let rows = thread.messages.suffix(12).flatMap(\.rows).count
            while count < min(rows, 12) {
                count += 1
                try? await Task.sleep(for: .milliseconds(8))
            }
            isReady = true
            try? await Task.sleep(for: .seconds(0.4))
            count = .max
        }
    }

    private var conversation: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if thread.older != nil, count == .max {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        // Only while nothing moves: the scroll view ignores a new position until then.
                        .task(id: isStill) { if isStill { await thread.loadOlder() } }
                }
                ForEach(thread.messages.flatMap(\.rows).suffix(count)) { row in
                    MessageRowView(row: row, threadId: thread.id, onPicture: show).padding(.top, row.index == 0 ? 26 : 14)
                }
                VStack(alignment: .leading, spacing: 26) {
                    ForEach(thread.outgoing) { OutgoingView(message: $0) }
                    if case let .lost(message) = thread.status {
                        Label(message, systemImage: "wifi.slash").font(.subheadline).foregroundStyle(Color.broken)
                    }
                    if thread.isRunning { DoingView(id: thread.id, doing: thread.doing) }
                    if let error = thread.item?.error, thread.item?.state == .failed { FailureView(error: error) }
                    RequestView(thread: thread)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 26)
            }
            .padding(.horizontal, 22)
            // Not a margin: when the bar grows, the end of the thread stays above it.
            .padding(.bottom, layout.barBottom + space.barHeight + 22)
            // The anchor does not follow a conversation that becomes longer than the screen.
            .frame(minHeight: layout.size.height - layout.top - Self.top, alignment: .top)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(followsEnd ? .bottom : .top, for: .sizeChanges)
        .contentMargins(.top, layout.top + Self.top, for: .scrollContent)
        .contentMargins(.bottom, layout.barBottom + space.barHeight, for: .scrollIndicators)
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
        .overlay(alignment: .bottomTrailing) { toBottom }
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

    private struct Above: Equatable {
        let first: String?
        let height: CGFloat
        let offset: CGFloat
    }

    @ViewBuilder
    private var toBottom: some View {
        if !isAtEnd, count == .max {
            Button("Aller à la fin", systemImage: "arrow.down") {
                followsEnd = true
                withAnimation(Space.spring) { position.scrollTo(edge: .bottom) }
            }
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.ink)
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive(), in: .circle)
            .padding(.trailing, SpaceLayout.edge + 4)
            .padding(.bottom, layout.barBottom + space.barHeight + 14)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private func show(_ picture: Picture, from frame: CGRect) {
        withAnimation(Space.spring) {
            space.gallery = Gallery(pictures: thread.pictures, current: picture.source, origin: frame)
        }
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
