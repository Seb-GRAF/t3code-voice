import SwiftUI

/// A row with the knot of a thread before its words.
struct KnotRow<Detail: View>: View {
    let id: String
    let state: ThreadState
    let title: String
    let place: String
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Knot(id: id, state: state)
                .frame(width: 32, height: 32)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
                detail.font(.subheadline)
                Text(place)
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
