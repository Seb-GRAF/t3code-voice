import SwiftUI

/// The Mac this iPhone talks to: whether it answers, what is left of its plan, and how to leave it.
struct MacSettings: View {
    @EnvironmentObject private var model: AppModel
    @Environment(VoiceSessionController.self) private var session
    @Environment(ThreadStore.self) private var store
    @State private var planLeft: PlanLeft?
    @State private var confirmForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text("Connexion").foregroundStyle(Color.ink)
                Spacer()
                status
            }
            .scenePadding(.horizontal)
            .frame(minHeight: 48)
            if let planLeft {
                SettingsLabel(title: "Forfait ChatGPT", detail: text(planLeft))
                    .scenePadding(.horizontal)
                    .padding(.vertical, 10)
                    .transition(.opacity)
            }
            Button { confirmForget = true } label: {
                Text("Oublier ce Mac")
                    .foregroundStyle(Color.broken)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .scenePadding(.horizontal)
                    .contentShape(.rect)
            }
            .buttonStyle(.row)
            .confirmationDialog("Oublier ce Mac ?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Oublier", role: .destructive) { Task { await model.forget() } }
            } message: {
                Text("Le jeton est effacé de cet iPhone, avec ce que tu as écrit et qui n'est pas parti. Pour le révoquer sur le Mac, lance « t3-voice devices revoke ».")
            }
        }
        .animation(.smooth(duration: 0.3), value: planLeft)
        .task { planLeft = await session.planLeft() }
    }

    @ViewBuilder
    private var status: some View {
        switch store.status {
        case .loading: Text("Connexion…").foregroundStyle(Color.inkSoft)
        case .live: Text("Connecté").foregroundStyle(Color.theirs)
        case let .lost(message): Text(message).foregroundStyle(Color.broken).multilineTextAlignment(.trailing)
        }
    }

    private func text(_ left: PlanLeft) -> String {
        let windows = [
            left.fiveHourPercentLeft.map { "\($0)\u{A0}% sur 5\u{A0}h" },
            left.weekPercentLeft.map { "\($0)\u{A0}% sur la semaine" },
        ]
        let rest = "Il reste \(windows.compactMap { $0 }.joined(separator: " et "))."
        guard let limit = left.callsStopUnder else { return rest }
        return "\(rest) Il faut \(limit)\u{A0}% pour appeler."
    }
}
