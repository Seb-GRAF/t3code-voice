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
}
