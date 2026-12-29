import SwiftUI

/// The model of the threads the user starts, typed or by voice.
struct NewThreadModelRow: View {
    @Environment(ThreadStore.self) private var store
    let catalog: ModelCatalog

    var body: some View {
        NavigationLink { NewThreadModelPage(catalog: catalog) } label: {
            HStack(spacing: 14) {
                SettingsLabel(title: "Modèle", detail: name)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
            }
            .scenePadding(.horizontal)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.row)
    }

    private var name: String {
        guard let choice = store.newThreadModel, let model = catalog.model(of: choice) else { return "Celui du projet" }
        return [model.name, catalog.effort(of: choice)?.label].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct NewThreadModelPage: View {
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings
    let catalog: ModelCatalog

    var body: some View {
        let choice = store.newThreadModel
        ScrollView {
            VStack(spacing: 14) {
                Button { settings.newThreadModel = nil } label: {
                    HStack(spacing: 14) {
                        SettingsLabel(title: "Celui du projet", detail: "Chaque projet garde le modèle choisi dans T3.")
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.yours)
                            .opacity(choice == nil ? 1 : 0)
                    }
                    .scenePadding(.horizontal)
                    .padding(.vertical, 10)
                    .contentShape(.rect)
                }
                .buttonStyle(.row)
                .accessibilityAddTraits(choice == nil ? .isSelected : [])
                ModelPanel(catalog: catalog, choice: choice) { settings.newThreadModel = $0 }
                    .padding(.horizontal, SpaceLayout.edge)
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Modèle")
        .navigationBarTitleDisplayMode(.inline)
    }
}
