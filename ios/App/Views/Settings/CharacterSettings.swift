import SwiftUI

/// How the character looks, each choice on the character itself.
struct CharacterSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            choices("Couleur", \.colour, name: \.title)
            choices("Yeux", \.eyes, name: \.title)
            choices("Tempérament", \.temper, name: \.title)
        }
        .id(colorScheme)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Under the words of the character.
        .padding(.leading, 50)
        .scenePadding(.horizontal)
        .padding(.vertical, 10)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .sensoryFeedback(.selection, trigger: settings.character)
    }

    private func choices<Choice: CaseIterable & Hashable>(
        _ title: String, _ part: WritableKeyPath<CharacterStyle, Choice>, name: KeyPath<Choice, String>
    ) -> some View where Choice.AllCases == [Choice] {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline).foregroundStyle(Color.inkSoft).padding(.leading, 10)
            HStack(spacing: 8) {
                ForEach(Choice.allCases, id: \.self) { choice in
                    let isChosen = choice == settings.character[keyPath: part]
                    Button { settings.character[keyPath: part] = choice } label: {
                        VStack(spacing: 8) {
                            CharacterPicture(style: settings.character.with(part, choice))
                                .overlay {
                                    Circle().stroke(Color.yours, lineWidth: 2).padding(-4).opacity(isChosen ? 1 : 0)
                                }
                            Text(choice[keyPath: name])
                                .font(.footnote)
                                .foregroundStyle(isChosen ? Color.ink : Color.inkSoft)
                                .fixedSize()
                        }
                        .frame(width: 64)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
    }
}

private extension CharacterStyle {
    func with<Choice>(_ part: WritableKeyPath<CharacterStyle, Choice>, _ choice: Choice) -> CharacterStyle {
        var style = self
        style[keyPath: part] = choice
        return style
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

private extension CharacterEyes {
    var title: String {
        switch self {
        case .round: "Ronds"
        case .small: "Petits"
        case .large: "Grands"
        }
    }
}

private extension CharacterTemper {
    var title: String {
        switch self {
        case .steady: "Posé"
        case .curious: "Curieux"
        }
    }
}

/// The character at the size it has in the bar. It does not move: a page of them costs nothing.
private struct CharacterPicture: View {
    @Environment(\.colorScheme) private var colorScheme
    let style: CharacterStyle
    @State private var picture: CGImage?

    var body: some View {
        ZStack {
            if let picture { Image(decorative: picture, scale: 1).resizable() }
        }
        .frame(width: 44 * OrbView.margin, height: 44 * OrbView.margin)
        .frame(width: 44, height: 44)
        .task(id: style) { picture = await CharacterRenderer.picture(style, side: 360, dark: colorScheme == .dark) }
    }
}
