import SwiftUI

/// The one text field of the app.
struct WritingField: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    @FocusState.Binding var writing: Bool
    /// The message goes into the agent's current turn, instead of after it.
    @State private var steers = false
    @State private var chipWidth: CGFloat = 0
    /// The camera or the library, over the app.
    @State private var origin: AddPhotos.Origin?
    /// The new thread on its way. Its photos can take a while.
    @State private var starting: Task<Void, Never>?
    /// A double tap on "Envoyer" must not press the button that takes its place.
    @State private var hasJustSent = false
    @ScaledMetric private var line: CGFloat = 22

    var body: some View {
        let field = space.field
        let hasChip = field == .thread || field == .newThread
        VStack(spacing: 0) {
            if !photos.wrappedValue.isEmpty {
                PhotosInField(photos: photos, onOpen: open)
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .opacity(space.choosesModel ? 0 : 1)
                    .transition(Self.onceThereIsRoom)
            }
            ZStack(alignment: .bottom) {
                TextField(placeholder, text: text, prompt: Text(placeholder).foregroundStyle(Color.inkSoft), axis: .vertical)
                    .padding(.leading, field == .thread ? 28 : 0)
                    .lineLimit(1...7)
                    .focused($writing)
                    .foregroundStyle(Color.ink)
                    .tint(Color.yours)
                    .submitLabel(field == .search ? .search : .return)
                    .onPastedPictures(perform: paste)
                    .padding(.leading, 18)
                    .padding(.trailing, isRoomy || space.choosesModel ? 18 : (hasChip ? chipWidth : 0) + (button == nil ? 14 : 56))
                    .padding(.top, 15)
                    .padding(.bottom, isRoomy ? 56 : 15)
                    .frame(minHeight: SpaceLayout.bar)
                    // The panel of the models covers it, except for a slice.
                    .opacity(space.choosesModel ? 0 : 1)
                HStack(spacing: 6) {
                    if isRoomy {
                        AddPhotos(count: photos.wrappedValue.count, opened: $origin)
                            .opacity(space.choosesModel ? 0 : 1)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                    Spacer(minLength: 0)
                    if hasChip {
                        chips.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidth = $0 }
                    }
                    if let button {
                        button
                            .disabled(starting != nil || hasJustSent || store.catalog == nil && space.field == .assistant && isEmpty)
                            .opacity(starting == nil ? 1 : 0.4)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .padding(6)
            }
            .overlay(alignment: .topLeading) {
                // Whom the text goes to.
                if field == .thread, let thread = space.thread {
                    Knot(id: thread.id, state: thread.item?.state ?? .idle)
                        .frame(width: 22, height: line)
                        .padding(15)
                        .opacity(space.choosesModel ? 0 : 1)
                        .id(thread.id)
                        .transition(Self.onceThereIsRoom)
                }
            }
            // The photos would take half of the height.
            .layoutPriority(1)
        }
        .contentShape(.rect)
        .onTapGesture { writing = true }
        // What comes with a taller field stays hidden until the glass is there.
        .clipShape(.rect(cornerRadius: SpaceLayout.bar / 2, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: SpaceLayout.bar / 2, style: .continuous))
        .animation(.snappy(duration: 0.25), value: text.wrappedValue.isEmpty)
        .animation(Space.spring, value: photos.wrappedValue)
        .modifier(PhotoOrigins(photos: photos, opened: $origin))
        // Back to what they were writing.
        .onChange(of: origin) { old, new in if old != nil, new == nil, space.field != .assistant { writing = true } }
        .onChange(of: space.newThread == nil) { _, isClosed in if isClosed { starting?.cancel() } }
        .onChange(of: text.wrappedValue) { _, new in
            if space.choosesModel { space.showModels(false) }
            // The return key makes a new line in a message, and ends a search.
            guard field == .search, new.contains("\n") else { return }
            text.wrappedValue = new.replacing("\n", with: "")
            writing = false
        }
    }

    /// The text moves aside first.
    private static let onceThereIsRoom = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.12)),
        removal: .opacity.animation(.easeOut(duration: 0.12))
    )

    /// Text on its own lines, and the choices under it.
    private var isRoomy: Bool {
        switch space.field {
        case .newThread: true
        case .thread, .decision: writing || !isEmpty
        case .assistant, .search: false
        }
    }

    private var isEmpty: Bool {
        photos.wrappedValue.isEmpty && text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var text: Binding<String> {
        @Bindable var space = space
        switch space.field {
        case .assistant: return $space.callText
        case .search: return $space.search
        case .newThread: return Binding { space.newThread?.text ?? "" } set: { space.newThread?.text = $0 }
        case .thread, .decision:
            guard let thread = space.recipient else { return .constant("") }
            return Binding { thread.draft } set: { thread.draft = $0 }
        }
    }

    private var photos: Binding<[Photo]> {
        switch space.field {
        case .assistant:
            // A photo from the home starts a thread.
            return Binding { [] } set: { photos in
                if let project = store.catalog?.projects.first { space.write(NewThread(project: project, photos: photos)) }
            }
        case .search: return .constant([])
        case .newThread: return Binding { space.newThread?.photos ?? [] } set: { space.newThread?.photos = $0 }
        case .thread, .decision:
            guard let thread = space.recipient else { return .constant([]) }
            return Binding { thread.photos } set: { thread.photos = $0 }
        }
    }

    private var placeholder: String {
        switch space.field {
        case .assistant: "Écris à T3"
        case .search: "Chercher un thread"
        case .newThread: "Que faut-il faire ?"
        case .decision: "Ta réponse"
        case .thread: space.thread?.takesAnswer == true ? "Ta réponse" : space.thread?.parent == nil ? "Écris à ce thread" : "Écris à cet agent"
        }
    }

    // MARK: Under the text

    @ViewBuilder
    private var chips: some View {
        let choosesTurn = space.field == .thread && space.thread?.isRunning == true && !isEmpty
        HStack(spacing: 6) {
            if choosesTurn {
                Button { steers.toggle() } label: { Text(steers ? "Tout de suite" : "Après ce tour").modifier(ChipText()) }
                    .buttonStyle(ChipStyle())
                    .accessibilityHint("Change quand l'agent reçoit le message")
            }
            if let choice = space.model(in: store.catalog) {
                ModelChip(choice: choice, catalog: store.catalog, isOpen: space.choosesModel, isShort: !isRoomy || choosesTurn) {
                    space.pressesModelChip = $0
                } action: {
                    space.showModels(!space.choosesModel)
                }
                .disabled(store.catalog == nil)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { space.modelChip = $0 }
            }
        }
    }

    private var button: FieldButton? {
        if space.field == .search {
            return space.search.isEmpty ? nil : FieldButton(title: "Effacer", symbol: "xmark", strong: false) { space.search = "" }
        }
        if !isEmpty {
            return FieldButton(title: "Envoyer", symbol: "arrow.up", strong: true, action: send)
        }
        if space.field == .assistant {
            return FieldButton(title: "Prendre une photo", symbol: "camera.fill", strong: false) { origin = .camera }
        }
        if space.field == .thread, let thread = space.thread, thread.isRunning {
            return FieldButton(title: "Arrêter l'agent", symbol: "stop.fill", strong: false) {
                Task { await store.stop(thread.id) }
            }
        }
        return nil
    }

    private func paste(_ pictures: [PastedPicture]) {
        photos.wrappedValue += pictures.prefix(AddPhotos.most - photos.wrappedValue.count).map { picture in
            store.photo { picture.data }
        }
    }

    private func open(_ photo: Photo, from frame: CGRect) {
        writing = false
        withAnimation(Space.spring) {
            space.gallery = Gallery(
                pictures: photos.wrappedValue.map { Picture(source: .photo($0), caption: "") },
                current: .photo(photo),
                origin: frame
            )
        }
    }

    private func send() {
        let words = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isEmpty else { return }
        hasJustSent = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            hasJustSent = false
        }
        switch space.field {
        case .search: break
        case .assistant:
            space.callText = ""
            writing = false
            space.flight = OrbFlight(thread: nil, place: SIMD2(0, -2.2), leaves: false, isUser: true)
            Task { if await !session.say(words) { space.callText = words } }
        case .newThread:
            guard let draft = space.newThread else { return }
            writing = false
            starting = Task {
                let id = await store.start(in: draft.project, text: words, photos: draft.photos, model: draft.model)
                if let id, !Task.isCancelled {
                    space.closeWriting()
                    space.open(store.open(id))
                }
                starting = nil
            }
        case .thread, .decision:
            guard let thread = space.recipient else { return }
            writing = false
            space.flight = OrbFlight(thread: thread.id, place: SIMD2(-0.7, 2), leaves: true, isUser: true)
            let mode: SendMode = thread.isRunning && steers ? .steer : .queue
            steers = false
            Task { if thread.takesAnswer { await thread.sendAnswer() } else { await thread.send(mode: mode) } }
        }
    }
}

private struct FieldButton: View {
    let title: String
    let symbol: String
    let strong: Bool
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .font(.body.weight(.bold))
            .foregroundStyle(strong ? Color.ground : Color.ink)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 40, height: 40)
            .background(strong ? Color.yours : Color.ink.opacity(0.08), in: .circle)
            .contentShape(.circle.inset(by: -4))
    }
}

/// The model that will answer, and how hard it will think.
private struct ModelChip: View {
    @Environment(Space.self) private var space
    let choice: ModelChoice
    let catalog: ModelCatalog?
    let isOpen: Bool
    /// Only the effort dial, next to a text on one line.
    let isShort: Bool
    let onPress: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        let name = catalog?.model(of: choice)?.name ?? choice.model
        Button(action: action) {
            ModelChipLabel(choice: choice, catalog: catalog, showsName: !isShort || isOpen)
                .modifier(LeavesWithDrop(animatableData: space.modelRise))
        }
        .buttonStyle(ChipStyle(isOpen: isOpen, onPress: onPress))
        .accessibilityLabel("Modèle : \([name, catalog?.effort(of: choice)?.label].compactMap { $0 }.joined(separator: ", "))")
    }
}

struct ModelChipLabel: View {
    let choice: ModelChoice
    let catalog: ModelCatalog?
    var showsName = true

    var body: some View {
        let model = catalog?.model(of: choice), effort = catalog?.effort(of: choice)
        let efforts = model?.efforts ?? [], level = efforts.count > 1 ? efforts.firstIndex { $0 == effort } : nil
        HStack(spacing: 8) {
            if showsName { Text(model?.name ?? choice.model) }
            // The bead of the effort dial, as small as it gets, or its bare thread.
            Capsule()
                .frame(width: 22, height: 2)
                .opacity(0.4)
                .overlay(alignment: .leading) {
                    if let level {
                        Circle()
                            .frame(width: 7, height: 7)
                            .offset(x: 15 * CGFloat(level) / CGFloat(efforts.count - 1))
                    }
                }
        }
        .modifier(ChipText())
    }
}

/// Gone while the drop that grows into the panel carries the same words, and back behind it.
private struct LeavesWithDrop: ViewModifier, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var animatableData: CGFloat

    func body(content: Content) -> some View {
        content.opacity(reduceMotion ? 1 : max(1 - animatableData * 12, (animatableData - 0.6) * 2.5))
    }
}

private struct ChipText: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .lineLimit(1)
            .padding(.horizontal, 13)
    }
}

private struct ChipStyle: ButtonStyle {
    var isOpen = false
    var onPress: (Bool) -> Void = { _ in }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOpen ? Color.yours : Color.inkSoft)
            .frame(height: 40)
            .background(Color.ink.opacity(0.05), in: .capsule)
            .contentShape(.capsule.inset(by: -4))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onChange(of: configuration.isPressed) { onPress($1) }
    }
}

extension Space {
    /// The model of what the text field writes to.
    func model(in catalog: ModelCatalog?) -> ModelChoice? {
        if let draft = newThread { return draft.model ?? draft.project.defaultModel ?? catalog?.defaultModel }
        return thread?.model
    }

    func choose(_ model: ModelChoice) {
        if newThread != nil { newThread?.model = model } else { thread?.nextModel = model }
    }
}
