import SwiftUI

/// One line of a conversation: a message of the user, or one block of the agent's page, so that a
/// long answer is only built as far as it shows.
struct MessageRow: Identifiable {
    let message: ThreadMessage
    /// Which block of the agent's message.
    let index: Int

    var id: String { "\(message.id) \(index)" }
}

extension ThreadMessage {
    var rows: [MessageRow] {
        role == .user ? [MessageRow(message: self, index: 0)] : text.blocks.indices.map { MessageRow(message: self, index: $0) }
    }
}

struct MessageRowView: View {
    let row: MessageRow
    /// What a subagent has to do.
    let isTask: Bool
    let threadId: String
    let onPicture: (Picture, CGRect) -> Void

    var body: some View {
        let message = row.message
        switch message.role {
        case .user where isTask: TaskView(text: message.text.source)
        case .user:
            VStack(alignment: .trailing, spacing: 10) {
                UserPictures(pictures: message.pictures(in: threadId), onOpen: onPicture)
                if !message.text.source.isEmpty { UserBubble(text: message.text.source) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
        case .assistant:
            MarkdownView(
                blocks: [message.text.blocks[row.index]],
                writing: message.streaming && row.index == message.text.blocks.count - 1,
                threadId: threadId,
                onPicture: onPicture
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The first message of a subagent, as the one that started it wrote it: often a long text.
private struct TaskView: View {
    let text: String
    @State private var isWhole = false

    var body: some View {
        Button { isWhole.toggle() } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sa consigne").font(.footnote.weight(.semibold)).foregroundStyle(Color.theirs)
                Text(text).font(.subheadline).foregroundStyle(Color.ink).lineLimit(isWhole ? nil : 5)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(Color.theirs.opacity(0.1), in: .rect(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(Space.spring, value: isWhole)
    }
}

struct UserBubble: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, part in
                // An answer quotes the question before it.
                if part.hasPrefix("> ") {
                    Text(part.dropFirst(2)).font(.subheadline).foregroundStyle(Color.inkSoft)
                } else {
                    Text(part).foregroundStyle(Color.ink)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Color.yoursFill, in: .rect(cornerRadius: 22, style: .continuous))
        .textSelection(.enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Toi : \(text)")
    }
}

/// The pictures of a message of the user: one as it is, several in rows of two.
private struct UserPictures: View {
    let pictures: [Picture]
    let onOpen: (Picture, CGRect) -> Void

    var body: some View {
        if pictures.count == 1 {
            PictureView(picture: pictures[0], maxHeight: 240, onOpen: onOpen)
        } else {
            ForEach(Array(stride(from: 0, to: pictures.count, by: 2)), id: \.self) { first in
                HStack(spacing: 10) {
                    ForEach(pictures[first..<min(first + 2, pictures.count)]) { picture in
                        PictureView(picture: picture, tile: CGSize(width: 118, height: 154), onOpen: onOpen)
                    }
                }
            }
        }
    }
}

/// A message on its way, or that waits: for the agent's turn to end, for the network, or for the user.
struct OutgoingView: View {
    let thread: OpenThread
    let message: OpenThread.Outgoing
    let onPicture: (Picture, CGRect) -> Void
    /// A message leaves in an instant: only a longer way needs words.
    @State private var takesLong = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            Group {
                UserPictures(pictures: message.photos.map { Picture(source: .photo($0), caption: "") }, onOpen: onPicture)
                if !message.text.isEmpty { UserBubble(text: message.text) }
            }
            .opacity(message.isTaken ? 1 : 0.55)
            if message.isTaken {
                if message.waitsForTurn {
                    Text("Partira après ce tour").font(.caption).foregroundStyle(Color.inkSoft)
                }
            } else if message.decisions.isEmpty, takesLong || message.delay != nil {
                wait.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .animation(Space.spring, value: message)
        .animation(Space.spring, value: takesLong)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task {
            try? await Task.sleep(for: .seconds(3))
            takesLong = true
        }
    }

    private var wait: some View {
        VStack(alignment: .trailing, spacing: 0) {
            // How old it is changes while it waits.
            TimelineView(.everyMinute) { _ in
                Text(reason).multilineTextAlignment(.trailing)
            }
            HStack(spacing: 24) {
                Button { thread.cancel(message) } label: { Text("Annuler").frame(minHeight: 44).contentShape(.rect) }
                    .foregroundStyle(message.needsUser ? Color.inkSoft : .yours)
                if message.needsUser {
                    Button { Task { await thread.sendAgain(message) } } label: { Text("Envoyer").frame(minHeight: 44).contentShape(.rect) }
                        .foregroundStyle(Color.yours)
                }
            }
            .fontWeight(.semibold)
            .buttonStyle(.plain)
        }
        .font(.footnote)
        .foregroundStyle(Color.inkSoft)
    }

    private var reason: String {
        let state = switch message.delay {
        case nil: "Pas encore parti."
        case .offline: "Pas de réseau. Partira dès qu'il revient, si l'app reste à l'écran."
        case .macAway: "Ton Mac ne répond pas. Partira dès qu'il répond, si l'app reste à l'écran."
        case .old: "Écrit \(message.writtenAt.short)."
        case .threadWentOn: "Le thread a continué depuis."
        }
        return "\(state)\nPerdu si tu fermes l'app."
    }
}
