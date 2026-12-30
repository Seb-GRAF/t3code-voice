import SwiftUI

/// A whole row to press: it sinks a little into the ground.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.ink.opacity(configuration.isPressed ? 0.06 : 0))
                    .padding(.horizontal, 8)
            }
            .animation(.smooth(duration: configuration.isPressed ? 0.08 : 0.3), value: configuration.isPressed)
    }
}

/// An answer to give, in the user's colour. Only what they sent is filled with it.
struct AnswerButtonStyle: ButtonStyle {
    /// The one that lets the agent act.
    var strong = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(strong ? Color.ground : Color.yours)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .background {
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                if strong { shape.fill(Color.yours) } else { shape.strokeBorder(Color.yours, lineWidth: 1) }
            }
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
}

extension ButtonStyle where Self == AnswerButtonStyle {
    static var answer: AnswerButtonStyle { AnswerButtonStyle() }
    static var strongAnswer: AnswerButtonStyle { AnswerButtonStyle(strong: true) }
}

extension Date {
    /// "à l'instant", "il y a 4 min", "lun. 14:20".
    var short: String {
        let seconds = Date().timeIntervalSince(self)
        if seconds < 60 { return "à l'instant" }
        if seconds < 24 * 3600 {
            return formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated).locale(Locale(identifier: "fr")))
        }
        return formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "fr")))
    }

    /// "19:00".
    var clock: String { formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "fr"))) }

    /// "19:00" or "demain 08:00": no pause goes further.
    var timeOfPause: String { Calendar.current.isDateInToday(self) ? clock : "demain \(clock)" }
}

extension View {
    /// What scrolls goes on under the header and the bar, up to the edges of the screen, where it
    /// blurs and fades. The fade at the bottom comes with the bar.
    func goesUnder(top: CGFloat, bottom: CGFloat, @ViewBuilder header: () -> some View = { EmptyView() }) -> some View {
        modifier(ScreenEdges(top: top, bottom: bottom, header: header()))
    }
}

private struct ScreenEdges<Header: View>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    let top: CGFloat
    let bottom: CGFloat
    let header: Header

    func body(content: Content) -> some View {
        content
            // The system blurs what goes under the words of a bar: without a text, there is no blur.
            .safeAreaBar(edge: .top, spacing: 0) {
                ZStack(alignment: .top) {
                    words.frame(maxWidth: .infinity, minHeight: top, maxHeight: top, alignment: .bottom)
                        .background(alignment: .bottom) { EdgeFade().scaleEffect(y: -1).offset(y: EdgeFade.before) }
                    header
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) { words.frame(height: bottom, alignment: .top) }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .scrollEdgeEffectHidden(isPlain, for: .vertical)
    }

    private var words: some View {
        Text(" ").accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// From nothing at its top to nearly the ground.
struct EdgeFade: View {
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    /// It starts this far from the header and the bar.
    static let before: CGFloat = 28

    var body: some View {
        // Slow at both ends, so that no line shows where it starts.
        let steps = [0, 0.06, 0.24, 0.5, 0.7, isPlain ? 1 : 0.8]
        VStack(spacing: 0) {
            LinearGradient(colors: steps.map { .ground.opacity($0) }, startPoint: .top, endPoint: .bottom)
                .frame(height: isPlain ? 56 : 110)
            Color.ground.opacity(steps.last!)
        }
        // More than the keyboard and the bar over it take.
        .frame(height: 800)
        .allowsHitTesting(false)
    }
}
