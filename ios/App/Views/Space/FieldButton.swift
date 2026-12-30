import SwiftUI

/// The round button at the end of a text field.
struct FieldButton: View {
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
