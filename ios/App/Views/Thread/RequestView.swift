import SwiftUI

extension EnvironmentValues {
    /// The question is alone on a card, which is put off as a whole.
    @Entry var isOnCard = false
    /// False while the user writes their own answer, for the question to have the place.
    @Entry var offersAnswers = true
}

/// What the thread waits for from the user, at the end of the conversation: a question, an open
/// decision, or a permission. Own words go in the text field.
struct RequestView: View {
    let thread: OpenThread
    /// The question that is in its place. Before, a second tap on the one before would answer it.
    @State private var settled: String?

    private var asked: String {
        "\(thread.request?.id ?? "") \(thread.answers?.next?.id ?? "") \(thread.decisions?.answers.count ?? 0)"
    }

    var body: some View {
        Group {
            switch thread.request {
            case .questions:
                if let answers = thread.answers, let question = answers.next ?? answers.questions.last {
                    QuestionView(
                        thread: thread,
                        question: question,
                        step: answers.questions.firstIndex(of: question)! + 1,
                        count: answers.questions.count
                    )
                    .id(question.id)
                }
            case let .permission(permission):
                PermissionView(thread: thread, permission: permission)
            case .answerInT3:
                VStack(alignment: .leading, spacing: 12) {
                    AskedWords(text: "Ça se passe sur ton Mac")
                    Text("T3 Code a besoin d'un secret ou d'une connexion.").foregroundStyle(Color.ink)
                }
            case nil:
                if let decisions = thread.decisions, let decision = decisions.next ?? decisions.decisions.last {
                    DecisionView(
                        thread: thread,
                        decision: decision,
                        step: min(decisions.answers.count + 1, decisions.decisions.count),
                        count: decisions.decisions.count
                    )
                    .id(decision)
                }
            }
        }
        .allowsHitTesting(settled == asked)
        .task(id: asked) {
            try? await Task.sleep(for: .seconds(0.4))
            if !Task.isCancelled { settled = asked }
        }
        // The last question stays while its answer is on its way.
        .disabled(thread.isAnswering || thread.answers.map { $0.next == nil } ?? thread.decisions.map { $0.next == nil } ?? false)
        // Only when that takes long.
        .opacity(thread.isAnswering ? 0.4 : 1)
        .animation(.smooth(duration: 0.2).delay(thread.isAnswering ? 0.35 : 0), value: thread.isAnswering)
        .transition(.asymmetric(
            insertion: .offset(x: 40).combined(with: .opacity),
            removal: .offset(x: -40).combined(with: .opacity)
        ))
        .animation(Space.spring, value: thread.answers)
        .animation(Space.spring, value: thread.decisions)
        .animation(Space.spring, value: thread.request)
    }
}

/// The question, how many are left, and the way back to the one before.
private struct AskedText: View {
    let text: String
    let step: Int
    let count: Int
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if count > 1 {
                HStack {
                    Text("\(step) sur \(count)").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
                    Spacer()
                    if step > 1 {
                        Button("Revenir", action: onBack)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.inkSoft)
                            .frame(minHeight: 44)
                    }
                }
            }
            AskedWords(text: text)
        }
    }
}

private struct AskedWords: View {
    @Environment(\.isOnCard) private var isOnCard
    let text: String

    var body: some View {
        Text(text)
            .font((isOnCard ? text.count > 120 ? Font.title2 : .title : .title3).weight(.semibold))
            .foregroundStyle(Color.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct QuestionView: View {
    @Environment(\.offersAnswers) private var offersAnswers
    let thread: OpenThread
    let question: AgentRequest.Question
    let step: Int
    let count: Int
    @State private var chosen: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AskedText(text: question.text, step: step, count: count) { thread.answers?.undo() }
                .padding(.bottom, 4)
            ForEach(offersAnswers ? question.options : [], id: \.value) { option in
                Button {
                    if question.multiSelect {
                        chosen.formSymmetricDifference([option.value])
                    } else {
                        answer([option.value])
                    }
                } label: {
                    HStack {
                        Text(option.label).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if question.multiSelect {
                            Image(systemName: chosen.contains(option.value) ? "checkmark.circle.fill" : "circle")
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                }
                .buttonStyle(.answer)
                .accessibilityAddTraits(chosen.contains(option.value) ? .isSelected : [])
            }
            if question.multiSelect, offersAnswers {
                Button { answer(question.options.map(\.value).filter(chosen.contains)) } label: {
                    Text("Valider").frame(maxWidth: .infinity)
                }
                .buttonStyle(.strongAnswer)
                .disabled(chosen.isEmpty)
                .opacity(chosen.isEmpty ? 0.4 : 1)
            }
        }
        .sensoryFeedback(.selection, trigger: chosen)
    }

    private func answer(_ values: [String]) {
        Task { await thread.answer(question, with: values) }
    }
}

/// A question to answer, or something the user must do on their side.
private struct DecisionView: View {
    @Environment(\.isOnCard) private var isOnCard
    @Environment(\.offersAnswers) private var offersAnswers
    let thread: OpenThread
    let decision: String
    let step: Int
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AskedText(text: decision, step: step, count: count) { thread.decisions?.undo() }
            if !offersAnswers {
                EmptyView()
            } else if decision.hasSuffix("?") {
                HStack(spacing: 10) {
                    choice("Oui") { await thread.answerDecision("Oui") }
                    choice("Non") { await thread.answerDecision("Non") }
                }
                Button("Choisis pour moi") { Task { await thread.answerDecision("Choisis pour moi") } }
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.yours)
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                HStack(spacing: 10) {
                    if !isOnCard || count > 1 { choice("Plus tard") { await thread.putOffDecision() } }
                    choice("C'est fait") { await thread.answerDecision("C'est fait") }
                }
            }
        }
    }

    private func choice(_ words: String, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: { Text(words).frame(maxWidth: .infinity) }
            .buttonStyle(.answer)
    }
}

/// Allowing asks for Face ID: it lets the agent act on the Mac.
private struct PermissionView: View {
    @Environment(\.isOnCard) private var isOnCard
    let thread: OpenThread
    let permission: AgentRequest.Permission

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskedWords(text: permission.prompt ?? "L'agent demande ton accord")
            if let reason = permission.reason { Text(reason).foregroundStyle(Color.ink) }
            Text(permission.permission)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Color.ink)
                .textSelection(.enabled)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isOnCard ? Color.ground : .surface, in: .rect(cornerRadius: 14, style: .continuous))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { answers }
                VStack(spacing: 10) { answers }
            }
        }
    }

    @ViewBuilder
    private var answers: some View {
        Button { decide(allow: false) } label: { Text("Refuser").fixedSize().frame(maxWidth: .infinity) }
            .buttonStyle(.answer)
        Button { decide(allow: true) } label: {
            Label("Autoriser", systemImage: "faceid").fixedSize().frame(maxWidth: .infinity)
        }
        .buttonStyle(.strongAnswer)
    }

    private func decide(allow: Bool) {
        Task { await thread.decide(permission, allow: allow) }
    }
}
