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
                ForEach(message.pictures(in: threadId)) { picture in
                    PictureView(picture: picture, maxHeight: 240, onOpen: onPicture)
                }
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

/// A message on its way, or that waits for the agent's turn to end.
struct OutgoingView: View {
    let message: OpenThread.Outgoing

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            UserBubble(text: message.text).opacity(message.messageId == nil ? 0.55 : 1)
            if message.waitsForTurn {
                Text("Partira après ce tour").font(.caption).foregroundStyle(Color.inkSoft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
