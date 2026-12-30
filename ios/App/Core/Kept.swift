import CryptoKit
import Foundation

/// What the user wrote and T3 does not have yet. It is all that the iPhone keeps when iOS closes the
/// app: nothing that T3 says is in it, nor what is said in a call.
struct Kept: Codable, Equatable {
    struct Draft: Codable, Equatable {
        let project: ModelCatalog.Project
        let model: ModelChoice?
        let text: String
        let photos: [UUID]
    }

    struct Thread: Codable, Equatable {
        /// See `OpenThread.startsIn`.
        let startsIn: ModelCatalog.Project?
        let text: String
        let photos: [UUID]
        let model: ModelChoice?
        let answers: [Answer]
        let messages: [Message]
        /// See `OpenThread.ownIds`.
        let ownIds: Set<String>
    }

    struct Answer: Codable, Equatable {
        let question: String
        let values: [String]
        let photos: [UUID]
    }

    struct Message: Codable, Equatable {
        let id: String
        let text: String
        let photos: [UUID]
        let mode: SendMode
        let model: ModelChoice?
        let writtenAt: Date
        let lastOfOthers: String?
    }

    var newThread: Draft?
    var threads: [String: Thread] = [:]

    var isEmpty: Bool { newThread == nil && threads.isEmpty }

    var photos: Set<UUID> {
        Set((newThread?.photos ?? []) + threads.values.flatMap { thread in
            thread.photos + thread.answers.flatMap(\.photos) + thread.messages.flatMap(\.photos)
        })
    }
}

/// An answer that waits for the ones to the other questions.
struct GivenAnswer: Equatable {
    /// Which question it is for, without the words of the agent.
    let question: String
    let values: [String]
    let photos: [Photo]

    static func key(of decision: String) -> String {
        Data(SHA256.hash(data: Data(decision.utf8))).base64EncodedString()
    }

    static func key(of question: AgentRequest.Question, in request: String) -> String {
        "\(request) \(question.id)"
    }
}

/// Where `Kept` is, and its photos next to it. iOS encrypts the files until the iPhone is unlocked
/// once, like the token, because a call goes on behind the locked screen. No backup has them.
struct KeptFiles {
    private let folder: URL
    private var list: URL { folder.appending(path: "kept.json") }

    init(folder: URL = .applicationSupportDirectory.appending(path: "Kept")) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        self.folder = folder
    }

    func load() -> Kept {
        guard let data = try? Data(contentsOf: list) else { return Kept() }
        return (try? JSONDecoder().decode(Kept.self, from: data)) ?? Kept()
    }

    /// `gone` are the photos that no longer wait.
    func save(_ kept: Kept, without gone: Set<UUID>) async {
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: list)
        } else if let data = try? JSONEncoder().encode(kept) {
            write(data, to: list)
        }
        for photo in gone { try? FileManager.default.removeItem(at: file(of: photo)) }
    }

    func photos() -> Set<UUID> {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Set(files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
    }

    func jpeg(of photo: UUID) -> Data? {
        try? Data(contentsOf: file(of: photo))
    }

    func save(_ jpeg: Data, of photo: UUID) {
        write(jpeg, to: file(of: photo))
    }

    private func file(of photo: UUID) -> URL {
        folder.appending(path: "\(photo.uuidString).jpg")
    }

    private func write(_ data: Data, to file: URL) {
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
