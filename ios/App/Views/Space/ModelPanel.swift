import SwiftUI

/// The models, above the bar and close to the thumb.
struct ModelPanel: View {
    @Environment(Space.self) private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Six rows, and half of the next one to say that there are more.
    @ScaledMetric private var listHeight: CGFloat = 312
    let catalog: ModelCatalog
    let choice: ModelChoice?
    let onChoose: (ModelChoice) -> Void
    @State private var agentId: String?
    @State private var showsOlder = false
    @State private var scroll = ScrollPosition(idType: String.self)

    var body: some View {
        let agent = catalog.agents.first { $0.id == agentId ?? choice?.instanceId } ?? catalog.agents.first
        VStack(alignment: .leading, spacing: 0) {
            if catalog.agents.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(catalog.agents) { item in
                            Button { (agentId, showsOlder) = (item.id, false) } label: {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(item.id == agent?.id ? Color.ink : Color.inkSoft)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .accessibilityAddTraits(item.id == agent?.id ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollIndicators(.hidden)
            }
            if let agent {
                let chosen = choice?.instanceId == agent.id ? choice?.model : nil
                let older = agent.models.filter(\.older)
                AtMost(height: listHeight) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(agent.models.filter { !$0.older } + older.filter { showsOlder || $0.id == chosen }) { model in
                                ModelRow(text: model.name, isChosen: model.id == chosen) {
                                    onChoose(catalog.choice(model, of: agent, keepingEffortOf: choice))
                                }
                                .transition(.opacity)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollPosition($scroll)
                    .scrollBounceBehavior(.basedOnSize)
                }
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, showsOlder ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 28)
                    }
                }
                .id(agent.id)
                if older.contains(where: { $0.id != chosen }) {
                    OlderButton(isOpen: showsOlder) { showsOlder.toggle() }
                }
            }
            if let choice, let model = catalog.model(of: choice), choice.instanceId == agent?.id, model.efforts.count > 1 {
                EffortDial(efforts: model.efforts, current: catalog.effort(of: choice)) { effort in
                    var choice = choice
                    choice.effort = effort.value
                    onChoose(choice)
                }
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
        .onChange(of: showsOlder) {
            // The chosen model stays in sight, once its row is there.
            guard let choice else { return }
            Task { withAnimation(reduceMotion ? nil : .snappy) { scroll.scrollTo(id: choice.model, anchor: .center) } }
        }
        .animation(reduceMotion ? nil : .snappy, value: showsOlder)
        .animation(.snappy, value: agent?.id)
        .animation(.snappy, value: choice?.model)
        .sensoryFeedback(.selection, trigger: choice)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(Color.ground.opacity(0.6)), in: .rect(cornerRadius: 30, style: .continuous))
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { space.choosesModel = false }
    }
}

/// As tall as its content, up to a height and to the place there is: a scroll view alone would take it all.
private struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: whole.width, height: min(whole.height, height, proposal.height ?? height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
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
            .foregroundStyle(Color.inkSoft)
            .padding(.horizontal, 22)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
        .accessibilityLabel(isOpen ? "Voir moins de modèles" : "Voir plus de modèles")
    }
}

/// How hard the model thinks: a bead that slides along a thread, from one level to the next.
private struct EffortDial: View {
    let efforts: [ModelCatalog.Effort]
    let current: ModelCatalog.Effort?
    let onChoose: (ModelCatalog.Effort) -> Void
    /// Where the finger holds the bead.
    @State private var held: CGFloat?

    var body: some View {
        let index = efforts.firstIndex { $0 == current } ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Effort").foregroundStyle(Color.inkSoft)
                Spacer()
                Text(current?.label ?? "").foregroundStyle(Color.yours).contentTransition(.opacity)
            }
            .font(.subheadline.weight(.semibold))
            GeometryReader { geometry in
                let bead: CGFloat = 28
                let step = (geometry.size.width - bead) / CGFloat(efforts.count - 1)
                let x = min(max(held ?? bead / 2 + CGFloat(index) * step, bead / 2), geometry.size.width - bead / 2)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.ink.opacity(0.12)).frame(height: 4)
                    Capsule().fill(Color.yours).frame(width: x, height: 4)
                    ForEach(efforts.indices, id: \.self) { stop in
                        let stopX = bead / 2 + CGFloat(stop) * step
                        Circle()
                            .fill(stopX <= x ? Color.yours : Color.inkSoft)
                            .frame(width: 8, height: 8)
                            .offset(x: stopX - 4)
                    }
                    Circle()
                        .fill(Color.yours)
                        .frame(width: bead, height: bead)
                        .scaleEffect(held == nil ? 1 : 1.2)
                        .offset(x: x - bead / 2)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            held = drag.location.x
                            let stop = min(max(Int(((drag.location.x - bead / 2) / step).rounded()), 0), efforts.count - 1)
                            if efforts[stop] != current { onChoose(efforts[stop]) }
                        }
                        .onEnded { _ in withAnimation(.snappy) { held = nil } }
                )
            }
            .frame(height: 44)
        }
        .padding(.horizontal, 22)
        .animation(.snappy, value: index)
        .accessibilityElement()
        .accessibilityLabel("Effort")
        .accessibilityValue(current?.label ?? "")
        .accessibilityAdjustableAction { direction in
            let next = index + (direction == .increment ? 1 : -1)
            if efforts.indices.contains(next) { onChoose(efforts[next]) }
        }
    }
}

private struct ModelRow: View {
    let text: String
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(text).font(.body.weight(isChosen ? .semibold : .regular))
                Spacer()
                if isChosen { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
            }
            .foregroundStyle(isChosen ? Color.yours : Color.ink)
            .padding(.horizontal, 22)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
