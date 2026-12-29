import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The lock screen and Dynamic Island while a conversation runs: the orb in the colour of the
/// microphone, its status, how long it has run, and the microphone, speaker and end buttons.
struct VoiceLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceActivityAttributes.self) { context in
            HStack(spacing: 14) {
                Orb(state: context.state).frame(width: 60, height: 60)
                Status(context: context)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    if context.state.live {
                        SpeakerButton(on: context.state.speaker)
                        MicrophoneButton(muted: context.state.muted)
                    }
                    EndButton()
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 16)
            .padding(.vertical, 14)
            .activityBackgroundTint(Color.ground)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Orb(state: context.state).frame(width: 60, height: 60)
                }
                DynamicIslandExpandedRegion(.center) {
                    Status(context: context)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    EndButton().frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.live {
                        HStack(spacing: 8) {
                            MicrophoneButton(muted: context.state.muted, isWide: true)
                            SpeakerButton(on: context.state.speaker)
                        }
                    }
                }
            } compactLeading: {
                Orb(state: context.state).frame(width: 28, height: 28)
            } compactTrailing: {
                Duration(since: context.attributes.startedAt)
                    .foregroundStyle(context.state.muted ? Color.inkSoft : Color.yours)
                    .frame(maxWidth: 44)
            } minimal: {
                Orb(state: context.state).frame(width: 28, height: 28)
            }
            .keylineTint(context.state.muted ? Color.inkSoft : Color.yours)
        }
    }
}

/// Undyed with the microphone closed, in the user's colour when it is open, and unwinding while
/// the call is not there.
private struct Orb: View {
    let state: VoiceActivityAttributes.ContentState

    var body: some View {
        Image(!state.live ? .orbSearching : state.muted ? .orbClosed : .orbOpen)
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
    }
}

private struct Status: View {
    let context: ActivityViewContext<VoiceActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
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
}

private struct Duration: View {
    let since: Date

    var body: some View {
        Text(since, style: .timer).monospacedDigit()
    }
}

private struct MicrophoneButton: View {
    let muted: Bool
    var isWide = false

    var body: some View {
        Button(intent: MuteSessionIntent()) {
            RoundButton(
                symbol: muted ? "mic.slash.fill" : "mic.fill",
                color: muted ? .ink : .ground,
                fill: muted ? .ink.opacity(0.12) : .yours,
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
    var body: some View {
        Button(intent: EndSessionIntent()) {
            RoundButton(symbol: "phone.down.fill", color: .broken, fill: .broken.opacity(0.16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Terminer l'appel")
    }
}

private struct RoundButton: View {
    let symbol: String
    let color: Color
    let fill: Color
    var isWide = false

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(color)
            .frame(width: isWide ? nil : 46, height: 46)
            .frame(maxWidth: isWide ? .infinity : nil)
            .background(fill, in: .capsule)
    }
}
