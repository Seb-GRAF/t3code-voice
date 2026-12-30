import SwiftUI

/// Where what the user shared goes, and the word they add to it. It leaves without the app.
struct ShareView: View {
    @Bindable var share: Share
    let close: () -> Void
    @State private var isLeaving = false
    @State private var hasLeft = false
    @FocusState private var writing: Bool

    var body: some View {
        NavigationStack {
            ScrollView { destinations.padding(.bottom, 16) }
                .scrollDismissesKeyboard(.interactively)
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .background(Color.ground)
                .navigationTitle("Envoyer à")
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button(role: .close, action: close) }
                }
                .safeAreaBar(edge: .bottom, spacing: 0) { field.padding(.horizontal, 16).padding(.bottom, 10) }
        }
        .overlay {
            if isLeaving {
                KnotTying(id: knot, title: title, isTied: hasLeft).transition(.opacity)
            }
        }
        .sensoryFeedback(.selection, trigger: share.destination) { old, _ in old != nil }
        .task { await share.load() }
    }

    // MARK: Where it goes

    @ViewBuilder
    private var destinations: some View {
        if let project = share.project {
            VStack(alignment: .leading, spacing: 0) {
                row(.newThread(project)) {
                    KnotRow(id: share.id, state: .idle, title: "Nouveau thread", place: project.title) {}
                } accessory: {
                    if share.projects.count > 1 { ProjectMenu(share: share) }
                }
                Text("Threads")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.inkSoft)
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(share.threads) { thread in
                    row(.thread(thread)) {
                        KnotRow(
                            id: thread.id,
                            state: thread.state,
                            title: thread.title,
                            place: [thread.project?.title, thread.updatedAt.short].compactMap { $0 }.joined(separator: " · ")
                        ) {}
                    }
                }
            }
            .transition(.opacity)
        } else {
            Text(share.problem.map { companionMessage(for: $0) + (canWorkLater($0) ? " Je réessaie tout seul." : "") } ?? "Je regarde tes threads…")
                .foregroundStyle(share.problem == nil ? Color.inkSoft : Color.broken)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
        }
    }

    private func row(
        _ destination: Share.Destination,
        @ViewBuilder label: () -> some View,
        @ViewBuilder accessory: () -> some View = { EmptyView() }
    ) -> some View {
        let isChosen = share.destination == destination
        return HStack(spacing: 0) {
            Button { share.destination = destination } label: { label() }
                .buttonStyle(.row)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            accessory()
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.yours)
                .opacity(isChosen ? 1 : 0)
                .frame(width: 24)
                .padding(.trailing, 24)
                .accessibilityHidden(true)
        }
    }

    private var knot: String {
        if case let .thread(thread) = share.destination { thread.id } else { share.id }
    }

    private var title: String {
        if case let .thread(thread) = share.destination { thread.title } else { "Nouveau thread · \(share.project?.title ?? "")" }
    }

    // MARK: What leaves

    private var field: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Before the threads are there, it is in their place.
            if let problem = share.problem, share.project != nil {
                Text(companionMessage(for: problem))
                    .font(.subheadline)
                    .foregroundStyle(Color.broken)
                    .padding([.horizontal, .top], 18)
                    .transition(.opacity)
            }
            if !share.photos.isEmpty {
                HStack(spacing: 10) { ForEach(share.photos) { SharedPhoto(photo: $0) } }.padding([.horizontal, .top], 14)
            }
            if let link = share.link { LinkLabel(link: link).padding([.horizontal, .top], 14) }
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Ajoute un mot", text: $share.text, prompt: Text("Ajoute un mot").foregroundStyle(Color.inkSoft), axis: .vertical)
                    .lineLimit(1...6)
                    .focused($writing)
                    .foregroundStyle(Color.ink)
                    .tint(Color.yours)
                    .padding(.leading, 18)
                    .padding(.vertical, 15)
                FieldButton(title: "Envoyer", symbol: "arrow.up", strong: true, action: send)
                    .padding(6)
                    .disabled(!canLeave)
                    .opacity(canLeave ? 1 : 0.4)
            }
        }
        .contentShape(.rect)
        .onTapGesture { writing = true }
        .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
        .animation(.smooth(duration: 0.3), value: share.problem == nil)
    }

    private var canLeave: Bool { share.destination != nil && !share.isEmpty }

    private func send() {
        writing = false
        withAnimation(.smooth(duration: 0.3)) { isLeaving = true }
        Task {
            if await share.send() {
                hasLeft = true
                try? await Task.sleep(for: .seconds(1.6))
                close()
            } else {
                withAnimation(.smooth(duration: 0.3)) { isLeaving = false }
            }
        }
    }
}

private struct ProjectMenu: View {
    let share: Share

    var body: some View {
        Menu {
            Picker("Projet", selection: Binding { share.project } set: { if let project = $0 { share.choose(project) } }) {
                ForEach(share.projects) { Text($0.title).tag(Optional($0)) }
            }
        } label: {
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.ink)
                .frame(width: 40, height: 40)
                .background(Color.ink.opacity(0.05), in: .circle)
                .contentShape(.circle.inset(by: -4))
        }
        .padding(.trailing, 10)
        .accessibilityLabel("Projet")
        .accessibilityValue(share.project?.title ?? "")
    }
}

private struct SharedPhoto: View {
    let photo: Photo
    @State private var image: UIImage?

    var body: some View {
        Color.ink.opacity(0.05)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) } }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 64)
            .overlay { PhotoSilk(photo: photo, cornerRadius: 14) }
            .task {
                guard let jpeg = await photo.jpeg else { return }
                let small = await UIImage(data: jpeg)?.byPreparingThumbnail(ofSize: CGSize(width: 256, height: 256))
                withAnimation(.smooth(duration: 0.25)) { image = small }
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel("Photo")
            .accessibilityValue(photo.stateLabel)
    }
}

private struct LinkLabel: View {
    let link: Share.Link

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 44)
                .background(Color.ink.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                if let title = link.title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink) }
                Text(link.url.host() ?? link.url.absoluteString).font(.footnote).foregroundStyle(Color.inkSoft)
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The knot of the thread ties while the message leaves, and closes once T3 has it.
private struct KnotTying: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String
    let title: String
    let isTied: Bool
    @State private var length: CGFloat = 0
    @State private var isClosed = false

    var body: some View {
        VStack(spacing: 28) {
            KnotLoop(id: id)
                .trim(from: 0, to: reduceMotion ? 1 : length)
                .stroke(Color.yours, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .frame(width: 112, height: 112)
                .scaleEffect(isClosed && !reduceMotion ? 1.06 : 1)
                .animation(.spring(duration: 0.5, bounce: 0.4), value: isClosed)
            VStack(spacing: 4) {
                Text(isClosed ? "Envoyé" : "Envoi…")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .contentTransition(.opacity)
                Text(title)
                    .foregroundStyle(Color.inkSoft)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ground)
        .accessibilityElement(children: .combine)
        .onAppear { withAnimation(.easeOut(duration: 2.4)) { length = 0.85 } }
        .onChange(of: isTied) {
            withAnimation(.easeInOut(duration: 0.4)) { length = 1 } completion: { isClosed = true }
            AccessibilityNotification.Announcement("Envoyé").post()
        }
        .sensoryFeedback(.success, trigger: isClosed)
    }
}
