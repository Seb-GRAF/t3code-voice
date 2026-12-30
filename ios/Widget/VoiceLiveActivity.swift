import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The lock screen and Dynamic Island while a conversation runs: the orb in the colour of the
/// microphone, its status, how long it has run, and the microphone, speaker and end buttons. When a
/// thread asks something, its question and its choices come under them.
struct VoiceLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceActivityAttributes.self) { context in
            Card(context: context).activityBackgroundTint(Color.ground)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Orb(state: state).frame(width: state.need == nil ? 52 : 44, height: state.need == nil ? 52 : 44)
                }
                DynamicIslandExpandedRegion(.center) {
                    // A question of two lines needs the place of the name of its thread.
                    if !state.asksInTwoLines {
                        // Beside two buttons, iOS leaves it only the middle.
                        Status(context: context, need: state.need, alignment: state.need == nil ? .leading : .center)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: state.need == nil ? .leading : .center)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 8) {
                        if state.need != nil, state.live { MicrophoneButton(muted: state.muted, size: 38) }
                        EndButton(size: state.need == nil ? 46 : 38)
                    }
                    .frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if case let .asks(ask) = state.need {
                        Question(ask: ask, isSmall: true)
                    } else if state.need == nil, state.live {
                        HStack(spacing: 8) {
                            MicrophoneButton(muted: state.muted, isWide: true)
                            SpeakerButton(on: state.speaker)
                        }
                    }
                }
            } compactLeading: {
                Orb(state: state).frame(width: 28, height: 28)
            } compactTrailing: {
                if state.waits {
                    Text("À toi").font(.subheadline.weight(.semibold)).foregroundStyle(Color.yours)
                } else {
                    Duration(since: context.attributes.startedAt)
                        .foregroundStyle(state.muted ? Color.inkSoft : Color.yours)
                        .frame(maxWidth: 44)
                }
            } minimal: {
                Orb(state: state).frame(width: 28, height: 28)
            }
            .keylineTint(state.muted && !state.waits ? Color.inkSoft : Color.yours)
            .widgetURL(state.link)
        }
    }
}

private extension VoiceActivityAttributes.ContentState {
    var waits: Bool {
        switch need {
        case .asks, .hidden: true
        case .sent, nil: false
        }
    }

    /// In the Dynamic Island.
    var asksInTwoLines: Bool {
        if case let .asks(ask) = need { ask.text.count > 36 } else { false }
    }

    /// Where a touch beside the buttons leads.
    var link: URL? {
        switch need {
        case let .asks(ask): DecisionLink(threadId: ask.threadId).url
        case .hidden: DecisionLink().url
        case .sent, nil: nil
        }
    }
}

/// The lock screen, which cuts what is higher than 160 points.
private struct Card: View {
    @Environment(\.isLuminanceReduced) private var isDim
    let context: ActivityViewContext<VoiceActivityAttributes>

    var body: some View {
        let state = context.state
        Group {
            if case let .asks(ask) = state.need, !isDim || !ask.isPrivate {
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        Orb(state: state).frame(width: 50, height: 50).padding(-5)
                        Status(context: context, need: state.need)
                        Spacer(minLength: 0)
                        HStack(spacing: 8) {
                            if state.live { MicrophoneButton(muted: state.muted, size: 40) }
                            EndButton(size: 40)
                        }
                    }
                    Question(ask: ask)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            } else {
                let need = if case .asks = state.need { VoiceActivityAttributes.Need.hidden(untilUnlocked: true) } else { state.need }
                HStack(spacing: 14) {
                    Orb(state: state).frame(width: 60, height: 60)
                    Status(context: context, need: need)
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        if state.live {
                            if state.need == nil { SpeakerButton(on: state.speaker) }
                            MicrophoneButton(muted: state.muted)
                        }
                        EndButton()
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 16)
                .padding(.vertical, 14)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .widgetURL(state.link)
    }
}

/// Undyed with the microphone closed, in the user's colour when it is open, and unwinding while
/// the call is not there.
private struct Orb: View {
    let state: VoiceActivityAttributes.ContentState

    var body: some View {
        Image("\(state.matter)-\(look)")
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
    }

    private var look: String {
        if case .sent = state.need { return "works" }
        return !state.live ? "searching" : state.muted ? "closed" : "open"
    }
}

/// Beside the orb: the call, or the thread that asks.
private struct Status: View {
    let context: ActivityViewContext<VoiceActivityAttributes>
    let need: VoiceActivityAttributes.Need?
    var alignment = HorizontalAlignment.leading

    var body: some View {
        VStack(alignment: alignment, spacing: 1) {
            switch need {
            case let .asks(ask):
                if let problem = ask.problem {
                    Text(problem).foregroundStyle(Color.broken).lineLimit(2)
                } else {
                    HStack(spacing: 6) {
                        Text(ask.thread).foregroundStyle(Color.inkSoft).lineLimit(1)
                        if ask.others > 0 {
                            Text("+\(ask.others)")
                                .foregroundStyle(Color.yours)
                                .layoutPriority(1)
                                .accessibilityLabel(ask.others == 1 ? "Un autre attend" : "\(ask.others) autres attendent")
                        }
                    }
                }
            case let .hidden(untilUnlocked):
                Text("Un thread t'attend").font(.headline).foregroundStyle(Color.yours).minimumScaleFactor(0.8)
                Text(untilUnlocked ? "Déverrouille pour lire" : "Touche pour ouvrir")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
            case let .sent(thread):
                if let thread { Text(thread).foregroundStyle(Color.inkSoft).lineLimit(1) }
                Text("Réponse envoyée").font(.headline).foregroundStyle(Color.theirs)
            case nil:
                Text(context.state.status)
                    .font(.headline)
                    .foregroundStyle(context.state.muted ? Color.ink : Color.yours)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Duration(since: context.attributes.startedAt)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
            }
        }
        .font(.footnote.weight(.semibold))
    }
}

/// What the thread asks, and a tap for each choice.
private struct Question: View {
    let ask: VoiceActivityAttributes.Ask
    /// The Dynamic Island has less height: the question stays whole.
    var isSmall = false

    var body: some View {
        VStack(alignment: .leading, spacing: isSmall ? 6 : 9) {
            Text(ask.text)
                .font((isSmall ? Font.subheadline : .callout).weight(.semibold))
                .fontDesign(ask.answers == .permission ? .monospaced : .default)
                .foregroundStyle(Color.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) { answers }
                .frame(height: isSmall ? 34 : 40)
                // The round corners of the Dynamic Island cut what is lower.
                .padding(.horizontal, isSmall ? 12 : 0)
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var answers: some View {
        switch ask.answers {
        case let .choices(choices):
            ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                Button(intent: AnswerIntent(ask: ask.id, choice: index)) { AnswerLabel(text: choice) }
            }
        case .permission:
            Button(intent: RefuseIntent(ask: ask.id)) {
                AnswerLabel(text: "Refuser", color: .ink, fill: .ink.opacity(0.12))
            }
            Link(destination: DecisionLink(threadId: ask.threadId, allows: ask.id).url) {
                AnswerLabel(text: "Autoriser", symbol: "faceid", color: .ground, fill: .yours)
            }
        case .inApp:
            Link(destination: DecisionLink(threadId: ask.threadId).url) {
                AnswerLabel(text: "Répondre dans T3 Voice", symbol: "arrow.up.forward.app")
            }
        }
    }
}

private struct AnswerLabel: View {
    let text: String
    var symbol: String?
    var color = Color.yours
    var fill = Color.yours.opacity(0.18)

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(fill, in: .capsule)
    }
}

private struct Duration: View {
    let since: Date

    var body: some View {
        Text(since, style: .timer).monospacedDigit()
    }
}

private struct MicrophoneButton: View {
    let muted: Bool
    var size: CGFloat = 46
    var isWide = false

    var body: some View {
        Button(intent: MuteSessionIntent()) {
            RoundButton(
                symbol: muted ? "mic.slash.fill" : "mic.fill",
                color: muted ? .ink : .ground,
                fill: muted ? .ink.opacity(0.12) : .yours,
                size: size,
                isWide: isWide
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? "Ouvrir le micro" : "Fermer le micro")
    }
}

private struct SpeakerButton: View {
    let on: Bool

    var body: some View {
        Button(intent: SpeakerSessionIntent()) {
            RoundButton(
                symbol: on ? "speaker.wave.3.fill" : "speaker.fill",
                color: on ? .theirs : .ink,
                fill: .ink.opacity(0.12)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Haut-parleur")
        .accessibilityValue(on ? "Activé" : "Désactivé")
    }
}

private struct EndButton: View {
    var size: CGFloat = 46

    var body: some View {
        Button(intent: EndSessionIntent()) {
            RoundButton(symbol: "phone.down.fill", color: .broken, fill: .broken.opacity(0.16), size: size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Terminer l'appel")
    }
}

private struct RoundButton: View {
    let symbol: String
    let color: Color
    let fill: Color
    var size: CGFloat = 46
    var isWide = false

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(color)
            .frame(width: isWide ? nil : size, height: size)
            .frame(maxWidth: isWide ? .infinity : nil)
            .background(fill, in: .capsule)
    }
}
