import SwiftUI

/// Where a new thread goes. What it must do is written in the text field, under the projects.
struct NewThreadView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let draft: NewThread
    let layout: SpaceLayout
    private static let top: CGFloat = 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nouveau thread")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 16)
                projects
            }
            .padding(.bottom, 12)
            .frame(minHeight: layout.barTop(space.barHeight) - layout.top - Self.top)
        }
        .scrollBounceBehavior(.basedOnSize)
        .goesUnder(top: layout.top + Self.top, bottom: layout.barBottom + space.barHeight)
        .background(Color.ground)
        .sensoryFeedback(.selection, trigger: draft.project)
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Projet")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.inkSoft)
                .padding(.horizontal, 24)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            // Before the Mac answers, only the one of the draft is known.
            ForEach(store.catalog?.projects ?? [draft.project]) { project in
                let isChosen = project.id == draft.project.id
                Button {
                    // The new project has its own model.
                    space.newThread = NewThread(project: project, text: draft.text, photos: draft.photos)
                } label: {
                    HStack {
                        Text(project.title).lineLimit(1)
                        Spacer()
                        if isChosen {
                            Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.yours)
                        }
                    }
                    .font(.title3.weight(isChosen ? .semibold : .regular))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 46)
                    .contentShape(.rect)
                }
                .buttonStyle(.row)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}
