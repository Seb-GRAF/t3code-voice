import SwiftUI

/// The bar at the bottom of every screen. Its text field writes to what is on screen: the
/// assistant, the search, the agent of a thread, or a new thread. The orb docks at its right.
struct BottomArea: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(Space.self) private var space
    let layout: SpaceLayout
    @FocusState.Binding var writing: Bool

    private var inCall: Bool { session.state != .idle }
    private var atOrb: Bool { space.dock < 0.5 }

    var body: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            // Its shapes come out of each other, and melt together again.
            GlassEffectContainer(spacing: SpaceLayout.gap) {
                VStack(spacing: SpaceLayout.gap) {
                    if inCall, !atOrb, !writing { CallStrip() }
                    bar
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                // A line more in the text shows at once.
                withAnimation(writing ? nil : Space.spring) { space.barHeight = height }
            }
            .background(alignment: .top) {
                EdgeFade()
                    .padding(.horizontal, -SpaceLayout.edge)
                    .offset(y: -EdgeFade.before)
                    .opacity(space.dock)
            }
        }
        .padding(.horizontal, SpaceLayout.edge)
        .padding(.bottom, layout.barBottom)
        .animation(Space.spring, value: writing)
        .animation(Space.spring, value: inCall)
        .animation(Space.spring, value: space.field)
        .animation(Space.spring, value: space.recipient?.takesAnswer)
    }

    private var bar: some View {
        HStack(alignment: .bottom, spacing: SpaceLayout.gap) {
            if space.field == .decision {
                if let card = space.decisions?.cards.first, card.settled == nil, !writing {
                    LaterButton(isForTheMac: card.isForTheMac)
                }
            } else if space.field != .thread, !(controlsCall && writing) {
                NewThreadButton(writing: $writing)
            }
            if space.field == .decision, space.recipient?.takesAnswer != true {
                Spacer(minLength: 0)
            } else if space.field == .thread, let thread = space.thread, thread.item?.readOnly == true, let parent = thread.parent {
                ReadOnlyBar(parent: parent, writing: $writing)
            } else {
                WritingField(writing: $writing)
            }
            // The text needs its place.
            if controlsCall, !writing {
                BarButton(
                    title: "Haut-parleur",
                    symbol: session.speaker ? "speaker.wave.3.fill" : "speaker.fill",
                    color: session.speaker ? .theirs : .ink,
                    action: session.toggleSpeaker
                )
                .disabled(!session.state.isLive)
                .accessibilityValue(session.speaker ? "Activé" : "Désactivé")
            }
            trailing
        }
        .frame(minHeight: SpaceLayout.bar)
    }

    /// On the home during a call, what the call needs is at the right of the text.
    private var controlsCall: Bool { inCall && space.field == .assistant }

    /// The place of the orb in its dock. In the middle, the button that ends the call has it.
    @ViewBuilder
    private var trailing: some View {
        if inCall {
            BarButton(title: "Terminer l'appel", symbol: "phone.down.fill", color: .brokenFill, strong: atOrb) {
                Task { await session.end() }
            }
            .opacity(1 - space.dock * 2.5)
            // Behind the docked orb, it must not show when the call ends.
            .glassEffectTransition(atOrb ? .matchedGeometry : .identity)
            .allowsHitTesting(atOrb)
            .accessibilityHidden(!atOrb)
        } else if space.dock > 0 {
            Color.clear.frame(width: max(0, (SpaceLayout.bar + SpaceLayout.gap) * space.dock - SpaceLayout.gap), height: 1)
        }
    }
}

/// Puts the card on screen off, like a finger that pulls it to the side.
private struct LaterButton: View {
    @Environment(Space.self) private var space
    let isForTheMac: Bool

    var body: some View {
        let isPulled = space.putsOff(space.cardPull)
        Button(action: space.putOffCard) {
            Text(isForTheMac ? "Compris" : "Plus tard")
                .font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isPulled ? Color.yours : Color.ink)
                .padding(.horizontal, 18)
                .frame(minHeight: SpaceLayout.bar)
                .contentShape(.capsule)
        }
        .scaleEffect(isPulled ? 1.08 : 1)
        .animation(.snappy(duration: 0.2), value: isPulled)
        .glassEffect(.regular.interactive(), in: .capsule)
        .contentShape(.accessibility, .capsule)
        .sensoryFeedback(.selection, trigger: isPulled)
    }
}

/// Instead of the text field, for a subagent that takes no message: the way to the one that does.
private struct ReadOnlyBar: View {
    @Environment(Space.self) private var space
    let parent: OpenThread
    @FocusState.Binding var writing: Bool

    var body: some View {
        let reader = sequence(first: parent, next: \.parent).first { $0.item?.readOnly != true } ?? parent
        Button {
            space.goBack(to: reader)
            writing = true
        } label: {
            HStack(spacing: 10) {
                Knot(id: reader.id, state: reader.item?.state ?? .idle).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pas de message ici, écris à")
                        .font(.caption)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(Color.inkSoft)
                    Text(reader.item?.title ?? "")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.yours)
                        .lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "square.and.pencil")
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(Color.yours)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .frame(minHeight: SpaceLayout.bar)
            .contentShape(.rect)
        }
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: SpaceLayout.bar / 2, style: .continuous))
        .accessibilityLabel("Écrire à \(reader.item?.title ?? "")")
        .accessibilityHint("Ce sous-agent ne prend pas de message")
    }
}

struct BarButton: View {
    let title: String
    let symbol: String
    var color = Color.ink
    var strong = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .font(.title3.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle((strong ? .white : color).opacity(isEnabled ? 1 : 0.35))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: SpaceLayout.bar, height: SpaceLayout.bar)
            .contentShape(.circle)
            .glassEffect(.regular.tint(strong ? color : nil).interactive(), in: .circle)
    }
}

/// Starts to write a new thread, and closes it again.
private struct NewThreadButton: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    @FocusState.Binding var writing: Bool

    var body: some View {
        let isOpen = space.newThread != nil, hasDraft = !isOpen && store.newThread != nil
        Button {
            if isOpen {
                writing = false
                space.closeWriting()
            } else if let project = store.catalog?.projects.first {
                space.writeThread(in: project)
                writing = true
            }
        } label: {
            Image(systemName: hasDraft ? "pencil" : "plus")
                .contentTransition(.symbolEffect(.replace))
                .font(.title3.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(Color.ink)
                .rotationEffect(.degrees(isOpen ? 45 : 0))
                .frame(width: SpaceLayout.bar, height: SpaceLayout.bar)
                .contentShape(.circle)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(isOpen ? "Fermer" : hasDraft ? "Reprendre le nouveau thread" : "Nouveau thread")
        .disabled(store.catalog == nil)
    }
}

/// During a call, what is said while the user is in the threads, over the bar. A press goes back to
/// the orb.
private struct CallStrip: View {
    @Environment(VoiceSessionController.self) private var session
    @Environment(Space.self) private var space

    var body: some View {
        HStack(spacing: 10) {
            // Away from the orb, which is what a thumb looks for during a call.
            Button("Terminer l'appel", systemImage: "phone.down.fill") { Task { await session.end() } }
                .labelStyle(.iconOnly)
                .font(.body)
                .foregroundStyle(Color.broken)
                .frame(width: SpaceLayout.bar, height: SpaceLayout.strip)
                .contentShape(.rect)
            Button(action: space.showOrb) {
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 18)
                    .frame(height: SpaceLayout.strip)
                    .contentShape(.rect)
            }
            .accessibilityHint("Revient à l'orbe")
        }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var text: String {
        guard session.state.isLive, let said = session.captions.last?.text else { return session.state.label ?? "" }
        var sentence = said
        said.enumerateSubstrings(in: said.startIndex..., options: .bySentences) { part, _, _, _ in sentence = part ?? said }
        return sentence
    }

    private var color: Color {
        guard session.state.isLive else { return session.state.isPaused ? .yours : .inkSoft }
        return switch session.captions.last?.speaker {
        case .user: .yours
        case .assistant: .ink
        case nil: .inkSoft
        }
    }
}
