import SwiftUI

/// Where a new thread goes. What it must do is written in the text field, under the projects.
struct NewThreadView: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let draft: NewThread
    let layout: SpaceLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nouveau thread")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 24)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 16)
            ViewThatFits(in: .vertical) {
                projects
                ScrollView { projects }
                    .mask {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
                        }
                    }
            }
        }
        .padding(.top, layout.top + 26)
        .padding(.bottom, layout.barBottom + space.barHeight + 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            ForEach(store.catalog?.projects ?? []) { project in
                let isChosen = project == draft.project
                Button {
                    // The new project has its own model.
                    space.newThread = NewThread(project: project, text: draft.text)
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
