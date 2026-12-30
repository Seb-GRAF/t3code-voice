import SwiftUI

/// How the character looks, each choice on the character itself.
struct CharacterSettings: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Couleur").font(.subheadline).foregroundStyle(Color.inkSoft).padding(.leading, 10)
            HStack(spacing: 8) {
                ForEach(CharacterColour.allCases, id: \.self) { colour in
                    let isChosen = colour == settings.characterColour
                    Button { settings.characterColour = colour } label: {
                        VStack(spacing: 8) {
                            CharacterPicture(colour: colour)
                                .overlay {
                                    Circle().stroke(Color.yours, lineWidth: 2).padding(-4).opacity(isChosen ? 1 : 0)
                                }
                            Text(colour.title)
                                .font(.footnote)
                                .foregroundStyle(isChosen ? Color.ink : Color.inkSoft)
                        }
                        .frame(width: 64)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Under the words of the character.
        .padding(.leading, 50)
        .scenePadding(.horizontal)
        .padding(.vertical, 10)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .sensoryFeedback(.selection, trigger: settings.characterColour)
    }
}

private extension CharacterColour {
    var title: String {
        switch self {
        case .violet: "Violet"
        case .pink: "Rose"
        case .ecru: "Écru"
        case .grey: "Gris"
        }
    }
}

/// The character at the size it has in the bar. It does not move: a page of them costs nothing.
private struct CharacterPicture: View {
    @Environment(\.colorScheme) private var colorScheme
    let colour: CharacterColour
    @State private var picture: CGImage?

    var body: some View {
        ZStack {
            if let picture { Image(decorative: picture, scale: 1).resizable() }
        }
        .frame(width: 44 * OrbView.margin, height: 44 * OrbView.margin)
        .frame(width: 44, height: 44)
        .task(id: colorScheme) { picture = await CharacterRenderer.picture(colour, side: 360, dark: colorScheme == .dark) }
    }
}
