import SwiftUI

extension EnvironmentValues {
    /// False until the decisions come.
    @Entry var hasArrived = true
}

/// The card goes back under the screen. SwiftUI no longer updates a view that leaves, only this.
struct Departure: Transition {
    let stack: DecisionStack
    let height: CGFloat
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        let leaves = phase == .didDisappear, fades = stack.cards.isEmpty || reduceMotion
        content
            .offset(y: leaves && !fades ? height : 0)
            .opacity(leaves && fades ? 0 : 1)
            .background { Color.ground.opacity(phase.isIdentity ? 1 : 0) }
    }
}

/// One decision fills the screen. Its answers are where the thumb is, and once it has one the next
/// card is already there.
struct DecisionsView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stack: DecisionStack
    let layout: SpaceLayout
    @State private var hasArrived = false

    var body: some View {
        let isOver = stack.cards.isEmpty
        ZStack {
            VStack(spacing: 14) {
                HStack(spacing: 4) {
                    Button(action: space.closeDecisions) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Fermer")
                    .opacity(hasArrived ? 1 : 0)
                    KnotStrand(ids: stack.cards.map(\.id))
                }
                .padding(.leading, SpaceLayout.edge)
                ZStack {
                    Color.clear
                    ForEach(stack.cards.prefix(2)) { card in
                        DecisionCard(stack: stack, card: card, isFront: card.id == stack.cards.first?.id)
                            .zIndex(-Double(card.depth))
                            .transition(CardExit(stack: stack, width: layout.size.width, reduceMotion: reduceMotion))
                    }
                }
                .padding(.horizontal, 10)
                .offset(y: hasArrived || reduceMotion ? 0 : layout.size.height)
                .opacity(hasArrived || !reduceMotion ? 1 : 0)
            }
            .padding(.top, layout.top + 4)
            .padding(.bottom, layout.barBottom + space.barHeight + 16)
            .opacity(isOver ? 0 : 1)
            if isOver { AllSettled(left: stack.left, isForTheMac: stack.leftIsForTheMac).transition(.opacity) }
        }
        .environment(\.hasArrived, hasArrived)
        // Under the list that goes down, it is in its place already.
        .onAppear { withAnimation(space.rise > 0.5 ? nil : Space.spring) { hasArrived = true } }
        .onChange(of: stack.news) { withAnimation(Space.spring) { stack.update() } }
        .task(id: stack.cards.count) { await stack.readAhead() }
        .task(id: stack.answeredIds) {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            await stack.readAnswered()
        }
        .onChange(of: stack.cards.first?.id) { AccessibilityNotification.ScreenChanged().post() }
        .sensoryFeedback(trigger: stack.cards.map(\.id)) { old, new in
            // An answer has its own, like all that reaches a thread.
            guard old.count >= new.count, old.first != new.first, stack.lastExit != .answered else { return nil }
            return .impact(flexibility: .soft)
        }
        .accessibilityAction(.escape, space.closeDecisions)
    }
}

/// "3 pour toi": opens them, one after the other.
struct DecisionsButton: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space

    var body: some View {
        Button { space.openDecisions(DecisionStack(store: store)) } label: {
            Text("\(store.waiting.count) pour toi")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.yours)
                .contentTransition(.numericText())
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(Color.yoursFill, in: .capsule)
                .frame(minHeight: 48)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Ouvre les décisions, l'une après l'autre")
    }
}

/// Answered, the card goes into its knot. Put off, it goes to the side and under the others.
private struct CardExit: Transition {
    let stack: DecisionStack
    let width: CGFloat
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        let leaves = phase == .didDisappear && !reduceMotion
        content
            .offset(x: leaves ? side * width : 0)
            .scaleEffect(leaves && side == 0 ? 0.03 : 1, anchor: UnitPoint(x: 0.23, y: -0.055))
            .opacity(phase.isIdentity || leaves && side != 0 ? 1 : 0)
    }

    private var side: CGFloat {
        guard case let .putOff(toRight) = stack.lastExit else { return 0 }
        return toRight ? 1 : -1
    }
}

private struct DecisionCard: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let stack: DecisionStack
    let card: DecisionStack.Card
    let isFront: Bool
    private static let question = "question"
    /// The height of all but the picture, which gets what is left.
    @State private var words: CGFloat = 0
    @State private var asked: CGFloat = 0
    /// It has come up from under the one before, or from under the screen.
    @State private var isInPlace = false

    var body: some View {
        let thread = card.thread
        VStack(spacing: 0) {
            Button { space.open(thread) } label: { title }.buttonStyle(.plain)
            GeometryReader { place in
                ScrollViewReader { scroll in
                    ScrollView {
                        content(height: place.size.height)
                            .padding(.horizontal, 22)
                            .padding(.top, 14)
                            .padding(.bottom, 22)
                            .frame(minHeight: place.size.height)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicatorsFlash(trigger: isFront)
                    // A question longer than the card starts with its first words, not with its answers.
                    .onChange(of: [asked, words, isFront ? 1 : 0]) {
                        if asked + 36 > place.size.height { scroll.scrollTo(Self.question, anchor: .top) }
                    }
                }
                // What scrolls fades under the title, and before the edge that shows under the card in front.
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                        Color.black
                        LinearGradient(colors: [.black, .clear, .clear], startPoint: .top, endPoint: .bottom).frame(height: 22)
                    }
                }
            }
        }
        .background(Color.surface, in: .rect(cornerRadius: 36, style: .continuous))
        .clipShape(.rect(cornerRadius: 36, style: .continuous))
        .shadow(color: .black.opacity(isFront ? 0.1 : 0), radius: 18, y: 6)
        .modifier(InStack(isFront: isFront))
        .allowsHitTesting(isFront && isInPlace)
        .task(id: isFront) {
            try? await Task.sleep(for: .seconds(0.45))
            if !Task.isCancelled { isInPlace = isFront }
        }
        .accessibilityHidden(!isFront)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Plus tard", space.putOffCard)
        .task(id: space.rise > 0.5) {
            // The page of the thread follows it already.
            if space.rise < 0.5 { await thread.follow() }
        }
        .task(id: card.settled) {
            guard card.settled != nil, (try? await Task.sleep(for: .seconds(1.3))) != nil else { return }
            withAnimation(Space.spring) { stack.dropSettled() }
        }
        .onChange(of: thread.answerProblem) { store.problem = nil }
        .onAppear { store.onScreen.insert(card.id) }
        .onDisappear { store.onScreen.remove(card.id) }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.thread.item?.title ?? "").font(.body.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(2)
                Text(origin).font(.footnote).foregroundStyle(Color.inkSoft).lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre le thread")
    }

    private var origin: String {
        if let parent = card.thread.parent?.item { return "Pour \(parent.title)" }
        guard let item = card.thread.item else { return "" }
        return [item.project?.title, item.updatedAt.short].compactMap { $0 }.joined(separator: " · ")
    }

    private func content(height: CGFloat) -> some View {
        let thread = card.thread
        return VStack(alignment: .leading, spacing: 20) {
            context(height: height)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 14) {
                if let settled = card.settled {
                    Label(settled, systemImage: "checkmark").font(.title.weight(.semibold)).foregroundStyle(Color.theirs)
                } else {
                    // All of it, above all what the user allows.
                    RequestView(thread: thread)
                        .environment(\.isOnCard, true)
                        .environment(\.offersAnswers, !space.layout.keyboard)
                        .fixedSize(horizontal: false, vertical: true)
                    if let problem = thread.answerProblem {
                        Text(problem).font(.subheadline).foregroundStyle(Color.broken)
                    }
                }
            }
            .id(Self.question)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { asked = $0 }
        }
    }

    /// What led to the question: the last words of the agent, and the last picture in them.
    @ViewBuilder
    private func context(height: CGFloat) -> some View {
        if let message = card.thread.messages.last(where: { $0.role == .assistant }) {
            let picture = message.pictures(in: card.id).last
            if let words = message.text.firstParagraph {
                Text(words).font(.body).foregroundStyle(Color.inkSoft).lineLimit(picture == nil ? 6 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.words = $0 }
            }
            if let picture {
                // Its caption and what is between them take 122.
                PictureView(picture: picture, maxHeight: max(120, height - words - asked - 122)) { picture, frame in
                    withAnimation(Space.spring) {
                        space.gallery = Gallery(pictures: card.thread.pictures, current: picture.source, origin: frame)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The front card follows the finger, and the one under it comes up as it leaves.
private struct InStack: ViewModifier {
    @Environment(Space.self) private var space
    let isFront: Bool

    func body(content: Content) -> some View {
        let left = min(1, abs(space.cardPull) / 260)
        content
            .scaleEffect(isFront ? 1 : 0.93 + 0.07 * left, anchor: .bottom)
            .offset(x: isFront ? space.cardPull : 0, y: isFront ? 0 : 10 * (1 - left))
    }
}

/// The strand without its knots. It is plucked once, then the user is back where they were.
private struct AllSettled: View {
    @Environment(Space.self) private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let left: Int
    /// All that is left needs a secret or a sign-in.
    let isForTheMac: Bool
    @State private var length: CGFloat = 0
    @State private var rings: CGFloat = 0

    var body: some View {
        Button(action: space.closeDecisions) {
            VStack(spacing: 28) {
                Text(words)
                    .font(.title.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Plucked(time: rings)
                    .trim(from: 0, to: length)
                    .stroke(left == 0 ? Color.theirs : Color.yours, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
                    .frame(height: 60)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Revient en arrière")
        .task {
            withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.45)) { length = 1 }
            if !reduceMotion { withAnimation(.linear(duration: 1.5).delay(0.4)) { rings = 1 } }
            guard (try? await Task.sleep(for: .seconds(2.2))) != nil else { return }
            space.closeDecisions()
        }
    }

    private var words: String {
        switch (left, isForTheMac) {
        case (0, _): "Tout est réglé"
        case (1, true): "Une décision t'attend sur ton Mac"
        case (1, false): "Une décision attend encore"
        case (_, true): "\(left) décisions t'attendent sur ton Mac"
        case (_, false): "\(left) décisions attendent encore"
        }
    }
}

/// A string that rings, and is still again at 1.
private struct Plucked: Shape {
    var time: CGFloat
    var animatableData: CGFloat {
        get { time }
        set { time = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let swing = time == 0 ? 0 : 26 * pow(1 - time, 2.4) * cos(time * 2 * .pi * 7)
        var path = Path()
        path.addLines((0...60).map { step in
            let place = CGFloat(step) / 60
            return CGPoint(x: rect.minX + rect.width * place, y: rect.midY + swing * sin(.pi * place))
        })
        return path
    }
}
