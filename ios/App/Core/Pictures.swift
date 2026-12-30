import Foundation

/// Where a picture of a thread is.
enum PictureSource: Hashable {
    case web(URL)
    /// A file on the Mac, that the companion reads.
    case file(threadId: String, path: String)
    /// A picture the user attached to a message.
    case attachment(threadId: String, id: String)
    /// One that this iPhone has.
    case photo(Photo)

    /// The source of `![alt](source)`.
    init(_ source: String, in threadId: String) {
        if source.hasPrefix("https://"), let url = URL(string: source) {
            self = .web(url)
        } else {
            self = .file(threadId: threadId, path: source)
        }
    }
}

/// A picture as a conversation shows it.
struct Picture: Hashable, Identifiable {
    let source: PictureSource
    let caption: String
    var id: PictureSource { source }
}

extension ThreadMessage {
    /// The pictures of the message, in the order the user sees them.
    func pictures(in threadId: String) -> [Picture] {
        attachments.map { Picture(source: $0.photo.map(PictureSource.photo) ?? .attachment(threadId: threadId, id: $0.id), caption: $0.name) }
            + (role == .assistant ? text.pictures : []).map {
                Picture(source: PictureSource($0.source, in: threadId), caption: $0.alt)
            }
    }
}
