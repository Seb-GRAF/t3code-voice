import SwiftUI

/// One thread in a list. When it waits for the user, the question itself is there.
struct ThreadRow: View {
    @Environment(ThreadStore.self) private var store
    let thread: ThreadItem

    var body: some View {
        KnotRow(id: thread.id, state: thread.state, title: thread.title, place: place) {
            detail.lineLimit(2)
            if store.hasWaitingMessage(thread.id) {
                Label("Ton message n'est pas parti", systemImage: "wifi.slash").foregroundStyle(Color.broken)
            }
        }
        .accessibilityLabel("\(thread.title). \(thread.state.label). \(place)")
        .onAppear { store.onScreen.insert(thread.id) }
        .onDisappear { store.onScreen.remove(thread.id) }
    }

    @ViewBuilder
    private var detail: some View {
        switch thread.state {
        case .waitingForInput: Text(thread.decisions.first ?? thread.asks ?? "A une question pour toi").foregroundStyle(Color.yours)
        case .waitingForApproval: Text(thread.state.label).foregroundStyle(Color.yours)
        case .failed: Text(thread.error ?? thread.state.label).foregroundStyle(Color.broken)
        case .running, .completed, .idle: EmptyView()
        }
    }

    private var place: String {
        [thread.project?.title, thread.updatedAt.short].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A thread that the list does not have, by the message that has not left for it.
struct UnlistedRow: View {
    let thread: OpenThread

    var body: some View {
        if let message = thread.outgoing.first {
            KnotRow(
                id: thread.id,
                state: .idle,
                title: message.text.isEmpty ? "Photo" : message.text,
                place: [thread.startsIn?.title, message.writtenAt.short].compactMap { $0 }.joined(separator: " · ")
            ) {
                if message.needsUser {
                    Text("Attend que tu l'envoies").foregroundStyle(Color.yours)
                } else if let delay = message.delay {
                    Label(delay == .offline ? "Pas de réseau" : "Ton Mac ne répond pas", systemImage: "wifi.slash")
                        .foregroundStyle(Color.broken)
                }
            }
        }
    }
}

private struct KnotRow<Detail: View>: View {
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
