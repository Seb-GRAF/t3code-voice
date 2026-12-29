import SwiftUI

/// One thread as a conversation.
struct ThreadView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let thread: OpenThread
    let layout: SpaceLayout
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true
    /// Until the user scrolls away, what arrives stays in view.
    @State private var followsEnd = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if thread.older != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .onAppear { Task { await thread.loadOlder() } }
                }
                ForEach(thread.messages) { message in
                    MessageView(message: message, threadId: thread.id, onPicture: show)
                }
                ForEach(thread.outgoing) { OutgoingView(message: $0) }
                if case let .lost(message) = thread.status {
                    Label(message, systemImage: "wifi.slash").font(.subheadline).foregroundStyle(Color.broken)
                }
                if thread.isRunning { DoingView(id: thread.id, doing: thread.doing) }
                if let error = thread.item?.error, thread.item?.state == .failed { FailureView(error: error) }
                RequestView(thread: thread)
            }
            .padding(.horizontal, 22)
            // Not a margin: when the bar grows, the end of the thread stays above it.
            .padding(.bottom, layout.barBottom + space.barHeight + 22)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(followsEnd ? .bottom : .top, for: .sizeChanges)
        .contentMargins(.top, layout.top + 74, for: .scrollContent)
        .contentMargins(.bottom, layout.barBottom + space.barHeight, for: .scrollIndicators)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 60
        } action: { _, atEnd in
            isAtEnd = atEnd
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
            // The anchor does not follow a conversation that just became longer than the screen.
            if followsEnd { position.scrollTo(edge: .bottom) }
        }
        .overlay(alignment: .top) { header }
        .overlay(alignment: .bottomTrailing) { toBottom }
        .overlay {
            if thread.status == .loading { ProgressView() }
        }
        .onScrollPhaseChange { old, new in
            if new == .interacting { followsEnd = false } else if new == .idle, old != .animating { followsEnd = isAtEnd }
        }
        .onChange(of: thread.outgoing.count) { old, new in
            guard new > old else { return }
            followsEnd = true
            withAnimation(Space.spring) { position.scrollTo(edge: .bottom) }
        }
        .task(id: thread.id) { await thread.follow() }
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

    @ViewBuilder
    private var toBottom: some View {
        if !isAtEnd, thread.status != .loading {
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

    private func show(_ picture: Picture, from frame: CGRect) {
        withAnimation(Space.spring) {
            space.gallery = Gallery(pictures: thread.pictures, current: picture.source, origin: frame)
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
