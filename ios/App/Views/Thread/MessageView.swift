import SwiftUI

/// One message: the user's in their colour, the agent's as a page.
struct MessageView: View {
    let message: ThreadMessage
    let threadId: String
    let onPicture: (Picture, CGRect) -> Void

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 10) {
                ForEach(message.pictures(in: threadId)) { picture in
                    PictureView(picture: picture, maxHeight: 240, onOpen: onPicture)
                }
                if !message.text.isEmpty { UserBubble(text: message.text) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
        case .assistant:
            AssistantText(message: message, threadId: threadId, onPicture: onPicture)
        }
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

/// The agent's Markdown. While it writes, the text changes up to 20 times a second: it is read
/// away from the main thread, and a change that comes meanwhile replaces the one before.
private struct AssistantText: View {
    let message: ThreadMessage
    let threadId: String
    let onPicture: (Picture, CGRect) -> Void
    @State private var markdown: Markdown?

    var body: some View {
        // `Markdown(…)` here is for the first frame only: a finished message has its height at once.
        MarkdownView(
            blocks: (markdown ?? Markdown(message.text)).blocks,
            writing: message.streaming,
            threadId: threadId,
            onPicture: onPicture
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: message.text) {
            let text = message.text
            let read = await Task.detached { Markdown(text) }.value
            if !Task.isCancelled { markdown = read }
        }
    }
}
