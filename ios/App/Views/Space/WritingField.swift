import SwiftUI

/// The one text field of the app.
struct WritingField: View {
    @EnvironmentObject private var session: VoiceSessionController
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    @FocusState.Binding var writing: Bool
    /// The message goes into the agent's current turn, instead of after it.
    @State private var steers = false
    @State private var chipWidth: CGFloat = 0
    @ScaledMetric private var line: CGFloat = 22

    var body: some View {
        let field = space.field
        let hasChip = field == .thread || field == .newThread
        ZStack(alignment: .bottom) {
            TextField(placeholder, text: text, prompt: Text(placeholder).foregroundStyle(Color.inkSoft), axis: .vertical)
                .padding(.leading, field == .thread ? 28 : 0)
                .lineLimit(1...7)
                .focused($writing)
                .foregroundStyle(Color.ink)
                .tint(Color.yours)
                .submitLabel(field == .search ? .search : .return)
                .padding(.leading, 18)
                .padding(.trailing, isRoomy || space.choosesModel ? 18 : (hasChip ? chipWidth : 0) + (button == nil ? 14 : 56))
                .padding(.top, 15)
                .padding(.bottom, isRoomy ? 56 : 15)
                .frame(minHeight: SpaceLayout.bar)
                // The panel of the models covers it, except for a slice.
                .opacity(space.choosesModel ? 0 : 1)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if hasChip {
                    chips.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidth = $0 }
                }
                if let button { button.transition(.scale(scale: 0.4).combined(with: .opacity)) }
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
                    // Once the text has made room for it.
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.12)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))
                    ))
            }
        }
        .contentShape(.rect)
        .onTapGesture { writing = true }
        .glassEffect(.regular, in: .rect(cornerRadius: SpaceLayout.bar / 2, style: .continuous))
        .animation(.snappy(duration: 0.25), value: text.wrappedValue.isEmpty)
        .onChange(of: text.wrappedValue) { _, new in
            if space.choosesModel { space.showModels(false) }
            // The return key makes a new line in a message, and ends a search.
            guard field == .search, new.contains("\n") else { return }
            text.wrappedValue = new.replacing("\n", with: "")
            writing = false
        }
    }

    /// Text on its own lines, and the choices under it.
    private var isRoomy: Bool {
        space.field == .newThread || space.field == .thread && (writing || !text.wrappedValue.isEmpty)
    }

    private var text: Binding<String> {
        @Bindable var space = space
        switch space.field {
        case .assistant: return $space.callText
        case .search: return $space.search
        case .newThread: return Binding { space.newThread?.text ?? "" } set: { space.newThread?.text = $0 }
        case .thread:
            guard let thread = space.thread else { return .constant("") }
            return Binding { thread.draft } set: { thread.draft = $0 }
        }
    }

    private var placeholder: String {
        switch space.field {
        case .assistant: "Écris à T3"
        case .search: "Chercher un thread"
        case .newThread: "Que faut-il faire ?"
        case .thread: takesAnswer ? "Ta réponse" : space.thread?.parent == nil ? "Écris à ce thread" : "Écris à cet agent"
        }
    }

    /// The text answers the question on screen.
    private var takesAnswer: Bool {
        guard let thread = space.thread else { return false }
        return thread.answers?.next?.allowsFreeAnswer == true || thread.request == nil && thread.decisions?.next != nil
    }

    // MARK: Under the text

    @ViewBuilder
    private var chips: some View {
        HStack(spacing: 6) {
            if space.field == .thread, space.thread?.isRunning == true, !text.wrappedValue.isEmpty {
                Button { steers.toggle() } label: { Text(steers ? "Tout de suite" : "Après ce tour").modifier(ChipText()) }
                    .buttonStyle(ChipStyle())
                    .accessibilityHint("Change quand l'agent reçoit le message")
            }
            if let choice = space.model(in: store.catalog) {
                ModelChip(choice: choice, catalog: store.catalog, isOpen: space.choosesModel, isShort: !isRoomy) {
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
        if !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return FieldButton(title: "Envoyer", symbol: "arrow.up", strong: true, action: send)
        }
        if space.field == .thread, let thread = space.thread, thread.isRunning {
            return FieldButton(title: "Arrêter l'agent", symbol: "stop.fill", strong: false) {
                Task { await store.stop(thread.id) }
            }
        }
        return nil
    }

    private func send() {
        let words = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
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
            Task {
                if let id = await store.start(in: draft.project, text: words, model: draft.model) {
                    space.closeWriting()
                    space.open(store.open(id))
                }
            }
        case .thread:
            guard let thread = space.thread else { return }
            writing = false
            space.flight = OrbFlight(thread: thread.id, place: SIMD2(-0.7, 2), leaves: true, isUser: true)
            Task { await send(words, to: thread) }
        }
    }

    private func send(_ words: String, to thread: OpenThread) async {
        if takesAnswer {
            thread.draft = ""
            if let question = thread.answers?.next {
                await thread.answer(question, with: [words])
            } else {
                await thread.answerDecision(words)
            }
        } else {
            await thread.send(mode: thread.isRunning && steers ? .steer : .queue)
            steers = false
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
