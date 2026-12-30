import SwiftUI

/// The agents, the models of the one on screen, and how hard the chosen model thinks. Its height
/// does not depend on what it shows, so that nothing moves under the finger.
struct ModelPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let catalog: ModelCatalog
    let choice: ModelChoice?
    let onChoose: (ModelChoice) -> Void
    @State private var agentId: String?

    init(catalog: ModelCatalog, choice: ModelChoice?, onChoose: @escaping (ModelChoice) -> Void) {
        (self.catalog, self.choice, self.onChoose) = (catalog, choice, onChoose)
        _agentId = State(initialValue: choice.flatMap(catalog.agent)?.id ?? catalog.agents.first?.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            if catalog.agents.count > 1 {
                AgentTabs(agents: catalog.agents, agentId: $agentId.animation(reduceMotion ? nil : .snappy))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
            RowsAndHalf {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(catalog.agents) { agent in
                            ModelList(agent: agent, choice: choice) { onChoose(catalog.choice($0, of: agent, keepingEffortOf: choice)) }
                                .equatable()
                                .containerRelativeFrame(.horizontal)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $agentId)
                .defaultScrollAnchor(UnitPoint(x: start(at: catalog.agents.firstIndex { $0.id == agentId }, of: catalog.agents.count), y: 0), for: .initialOffset)
                .scrollIndicators(.hidden)
            }
            .padding(.bottom, 8)
            EffortDial(model: choice.flatMap(catalog.model), current: choice.flatMap(catalog.effort)) { effort in
                guard var choice else { return }
                choice.effort = effort.value
                onChoose(choice)
            }
        }
        .padding(.vertical, 12)
        .sensoryFeedback(.selection, trigger: choice)
    }
}

/// Seven rows, or as many as there is room for, and always half of the next one: a list that ended
/// with a whole row would hide that there are more.
private struct RowsAndHalf: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // The fade at the end of the list hides half of its 24 points.
        let half = ModelList.row / 2 + 12, rows = ((proposal.height ?? .infinity) - half) / ModelList.row
        return CGSize(width: proposal.width ?? 0, height: min(max(rows.rounded(.down), 0), 7) * ModelList.row + half)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The anchor that shows one of the parts of a scroll view from its first frame.
private func start(at index: Int?, of count: Int) -> CGFloat {
    CGFloat(index ?? 0) / CGFloat(max(count - 1, 1))
}

/// The system's own control, with the width each name needs: SwiftUI's gives them all the same one.
private struct AgentTabs: UIViewRepresentable {
    let agents: [ModelCatalog.Agent]
    @Binding var agentId: String?

    func makeUIView(context: Context) -> Tabs {
        let tabs = Tabs()
        tabs.apportionsSegmentWidthsByContent = true
        for (index, agent) in agents.enumerated() {
            tabs.insertSegment(action: UIAction(title: agent.name) { _ in agentId = agent.id }, at: index, animated: false)
        }
        return tabs
    }

    func updateUIView(_ tabs: Tabs, context: Context) {
        tabs.selectedSegmentIndex = agents.firstIndex { $0.id == agentId } ?? 0
    }

    final class Tabs: UISegmentedControl {
        /// It would refuse the finger that pulls the panel down.
        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            recognizer.view != self || super.gestureRecognizerShouldBegin(recognizer)
        }
    }
}

/// Equatable so that a change of agent moves the lists without building them again.
private struct ModelList: View, Equatable {
    nonisolated static let row: CGFloat = 44
    let agent: ModelCatalog.Agent
    let choice: ModelChoice?
    let onChoose: (ModelCatalog.Model) -> Void
    @State private var showsOlder = false
    /// The older model that was chosen when the list folded: it stays with the latest ones.
    @State private var kept: ModelChoice?
    @State private var position = ScrollPosition()

    init(agent: ModelCatalog.Agent, choice: ModelChoice?, onChoose: @escaping (ModelCatalog.Model) -> Void) {
        (self.agent, self.choice, self.onChoose) = (agent, choice, onChoose)
        _kept = State(initialValue: choice)
    }

    nonisolated static func == (one: ModelList, other: ModelList) -> Bool {
        one.agent == other.agent && one.choice == other.choice
    }

    var body: some View {
        let (first, others) = agent.models(keeping: kept)
        ScrollView {
            VStack(spacing: 0) {
                rows(first)
                if !others.isEmpty {
                    OlderButton(isOpen: showsOlder) {
                        if showsOlder {
                            withAnimation(.snappy) {
                                (kept, showsOlder) = (choice, false)
                                position.scrollTo(id: "older", anchor: .bottom)
                            }
                        } else {
                            // All at once: a list that grows little by little does not scroll past its old end.
                            showsOlder = true
                            withAnimation(.snappy) { position.scrollTo(id: others[min(2, others.count - 1)].id, anchor: .bottom) }
                        }
                    }
                    .id("older")
                    if showsOlder { rows(others).transition(.opacity.animation(.snappy)) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition($position)
        // The chosen model can be too low to be in sight.
        .defaultScrollAnchor(UnitPoint(x: 0, y: start(at: first.firstIndex(where: isChosen), of: first.count)), for: .initialOffset)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
            }
        }
    }

    private func rows(_ models: [ModelCatalog.Model]) -> some View {
        ForEach(models) { model in
            ModelRow(name: model.name, isChosen: isChosen(model)) { onChoose(model) }
        }
    }

    private func isChosen(_ model: ModelCatalog.Model) -> Bool {
        choice?.instanceId == agent.id && choice?.model == model.id
    }
}

private struct OlderButton: View {
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(isOpen ? "Voir moins" : "Voir plus").contentTransition(.opacity)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).rotationEffect(.degrees(isOpen ? 180 : 0))
                Spacer()
            }
            .animation(.snappy, value: isOpen)
            .foregroundStyle(Color.inkSoft)
            .padding(.horizontal, 22)
            .frame(minHeight: ModelList.row)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
        .accessibilityLabel(isOpen ? "Voir moins de modèles" : "Voir plus de modèles")
    }
}

private struct ModelRow: View {
    let name: String
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(name).font(.body.weight(isChosen ? .semibold : .regular)).multilineTextAlignment(.leading)
                Spacer()
                if isChosen { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
            }
            .foregroundStyle(isChosen ? Color.yours : Color.ink)
            .padding(.horizontal, 22)
            .frame(minHeight: ModelList.row)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// How hard the chosen model thinks, whichever agent is on screen: a bead that slides along a
/// thread, from one level to the next. The thread is bare for a model without levels.
private struct EffortDial: View {
    let model: ModelCatalog.Model?
    let current: ModelCatalog.Effort?
    let onChoose: (ModelCatalog.Effort) -> Void
    /// Where the finger holds the bead.
    @State private var held: CGFloat?
    private let bead: CGFloat = 28

    private var efforts: [ModelCatalog.Effort] { model?.efforts ?? [] }
    private var hasLevels: Bool { efforts.count > 1 }

    var body: some View {
        let index = efforts.firstIndex { $0 == current } ?? 0
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text("Effort").fontWeight(.semibold).layoutPriority(1)
                Text(model?.name ?? "").truncationMode(.middle)
                Spacer()
                Text(hasLevels ? current?.label ?? "" : "Aucun réglage")
                    .fontWeight(.semibold)
                    .foregroundStyle(hasLevels ? Color.yours : Color.inkSoft)
                    .contentTransition(.opacity)
                    .layoutPriority(1)
            }
            .lineLimit(1)
            .font(.subheadline)
            .foregroundStyle(Color.inkSoft)
            GeometryReader { geometry in
                let length = geometry.size.width - bead, step = length / CGFloat(max(efforts.count - 1, 1))
                let x = min(max((held ?? CGFloat(index) * step + bead / 2) - bead / 2, 0), length)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.ink.opacity(0.12)).frame(height: 4)
                    if hasLevels {
                        Capsule().fill(Color.yours).frame(width: x + bead / 2, height: 4)
                        ForEach(Array(efforts.enumerated()), id: \.element.id) { stop, _ in
                            Circle()
                                .fill(CGFloat(stop) * step <= x ? Color.yours : Color.inkSoft)
                                .frame(width: 8, height: 8)
                                .offset(x: CGFloat(stop) * step + bead / 2 - 4)
                        }
                        Circle()
                            .fill(Color.yours)
                            .frame(width: bead, height: bead)
                            .scaleEffect(held == nil ? 1 : 1.2)
                            .offset(x: x)
                    }
                }
                .frame(maxHeight: .infinity)
                .overlay {
                    if hasLevels {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture { choose(at: $0.x, step: step) }
                            .gesture(BeadDrag { x in
                                held = x
                                if let x { choose(at: x, step: step) }
                            })
                    }
                }
            }
            .frame(height: 44)
        }
        .padding(.horizontal, 22)
        .animation(.snappy, value: index)
        .animation(.snappy, value: model)
        .animation(.snappy, value: held == nil)
        .accessibilityElement()
        .accessibilityLabel("Effort")
        .accessibilityValue(current?.label ?? "Aucun réglage")
        .accessibilityAdjustableAction { direction in
            let next = index + (direction == .increment ? 1 : -1)
            if efforts.indices.contains(next) { onChoose(efforts[next]) }
        }
    }

    private func choose(at x: CGFloat, step: CGFloat) {
        let stop = min(max(Int(((x - bead / 2) / step).rounded()), 0), efforts.count - 1)
        if efforts[stop] != current { onChoose(efforts[stop]) }
    }
}

/// Where a finger is along the thread, and nil once it leaves.
private struct BeadDrag: UIGestureRecognizerRepresentable {
    let onMove: (CGFloat?) -> Void

    func makeUIGestureRecognizer(context: Context) -> SidewaysDrag { SidewaysDrag() }

    func handleUIGestureRecognizerAction(_ recognizer: SidewaysDrag, context: Context) {
        let isHeld = recognizer.state == .began || recognizer.state == .changed
        onMove(isHeld ? context.converter.localLocation.x : nil)
    }
}

/// Starts sooner than the system's, and leaves up and down to the panel.
private final class SidewaysDrag: UIGestureRecognizer {
    private var start = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        start = location(in: nil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else { return state = .changed }
        let x = abs(location(in: nil).x - start.x), y = abs(location(in: nil).y - start.y)
        if max(x, y) > 3 { state = x > y ? .began : .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }
}

/// The panel over the bar it belongs to. The keyboard stays: nothing under the panel moves.
struct ModelPicker<Bar: View>: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let layout: SpaceLayout
    @ViewBuilder let bar: Bar

    var body: some View {
        ZStack(alignment: .bottom) {
            ModelScrim()
            bar
            // A tap beside the panel only closes it. The bar itself keeps its touches: without
            // them, its text field would lose the keyboard.
            if space.choosesModel {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { space.showModels(false) }
                    .accessibilityLabel("Fermer")
                    .accessibilityAddTraits(.isButton)
            }
            if let catalog = store.catalog {
                let choice = space.model(in: catalog)
                ModelPanel(catalog: catalog, choice: choice, onChoose: space.choose)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { space.showModels(false) }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .modifier(GrowFromChip(chip: choice.map { ModelChipLabel(choice: $0, catalog: catalog) }))
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { space.modelPull = space.modelChip.minY - $0 }
                    .padding(.horizontal, SpaceLayout.edge)
                    .padding(.top, layout.top + 6)
                    .padding(.bottom, layout.barBottom + SpaceLayout.bar + 10)
            }
        }
    }
}

private struct ModelScrim: View {
    @Environment(Space.self) private var space

    var body: some View {
        Color.ground.opacity(space.modelRise * 0.7).allowsHitTesting(false)
    }
}

/// The chip swells into the panel as one drop of glass, and the panel shrinks back into it. Only this
/// reads how far it is: a tap or a finger moves the panel without building it again.
private struct GrowFromChip: ViewModifier {
    @Environment(Space.self) private var space
    let chip: ModelChipLabel?
    /// The first panel takes several frames to build: it is built ahead, before any press.
    @State private var isReady = false

    func body(content: Content) -> some View {
        content
            .onAppear { isReady = true }
            .modifier(Drop(
                animatableData: space.modelRise,
                chip: chip,
                place: space.modelChip,
                // From the moment the finger is on the chip, so that the tap only has to move it.
                isBuilt: space.choosesModel || space.pressesModelChip || !isReady
            ) { space.shownModelRise = $0 })
    }
}

private struct Drop: ViewModifier, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 in the chip, 1 in place. The finger can hold it anywhere on the way.
    var animatableData: CGFloat
    let chip: ModelChipLabel?
    /// Where the chip is on the screen.
    let place: CGRect
    let isBuilt: Bool
    let onMove: (CGFloat) -> Void

    func body(content: Content) -> some View {
        onMove(animatableData)
        let rise = reduceMotion ? 1 : max(0, animatableData), opacity = reduceMotion ? animatableData : 1
        return ZStack {
            if animatableData > 0 || isBuilt {
                content
                    .visualEffect { [place] content, geometry in
                        let panel = geometry.frame(in: .global), drop = panel.drop(from: place, rise: rise)
                        return content
                            .scaleEffect(0.8 + 0.2 * rise, anchor: .bottom)
                            .offset(x: drop.midX - panel.midX, y: drop.maxY - panel.maxY)
                            .blur(radius: 14 * max(0, 0.75 - rise))
                            .opacity((rise - 0.15) * 2)
                    }
                    .overlay {
                        GeometryReader { geometry in
                            let panel = geometry.frame(in: .global), drop = panel.drop(from: place, rise: rise)
                            chip
                                .frame(width: place.width)
                                .frame(width: drop.width, height: place.height, alignment: .trailing)
                                .scaleEffect(1 + 0.5 * rise, anchor: .trailing)
                                .blur(radius: 14 * rise)
                                .foregroundStyle(Color.inkSoft)
                                .opacity(animatableData > 0 ? 1 - rise * 3 : 0)
                                .offset(x: drop.minX - panel.minX, y: drop.maxY - place.height - panel.minY)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .mask {
                        GeometryReader { geometry in
                            let panel = geometry.frame(in: .global), drop = panel.drop(from: place, rise: rise)
                            // The rows it still hides melt into its upper edge.
                            drop.shape(rise: rise)
                                .fill(LinearGradient(colors: [.black.opacity(pow(rise, 4)), .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: min(1, 72 / drop.height))))
                                .frame(width: drop.width, height: drop.height)
                                .offset(x: drop.minX - panel.minX, y: drop.minY - panel.minY)
                        }
                    }
                    .background {
                        GeometryReader { geometry in
                            let panel = geometry.frame(in: .global), drop = panel.drop(from: place, rise: rise)
                            Color.clear
                                .glassEffect(.regular.tint(Color.ground.opacity(0.6 * min(1, rise * 2))), in: drop.shape(rise: rise))
                                .frame(width: drop.width, height: drop.height)
                                .offset(x: drop.minX - panel.minX, y: drop.minY - panel.minY)
                        }
                        .opacity(rise * 12)
                    }
                    .opacity(opacity)
                    // On its way it passes over the chip, and a second tap there is for the chip.
                    .allowsHitTesting(animatableData > 0.9)
            }
        }
    }
}

private extension CGRect {
    /// Where the glass is on its way from the chip to this place: it swells to the sides first, and
    /// lets go of the bar last.
    nonisolated func drop(from chip: CGRect, rise: CGFloat) -> CGRect {
        let wide = 1 - pow(max(0, 1 - rise), 1.6), off = pow(rise, 1.6)
        let left = chip.minX + (minX - chip.minX) * wide, right = chip.maxX + (maxX - chip.maxX) * wide
        let top = chip.minY + (minY - chip.minY) * rise, bottom = chip.maxY + (maxY - chip.maxY) * off
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    func shape(rise: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: min(height / 2, 20 + 14 * rise), style: .continuous)
    }
}
