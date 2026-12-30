import Foundation
import Observation

/// What another app shared, on its way to a thread without the app.
@MainActor
@Observable
final class Share {
    enum Destination: Hashable {
        case newThread(ModelCatalog.Project)
        case thread(ThreadItem)
    }

    /// A page of Safari. T3 gets it as text.
    struct Link: Equatable {
        let title: String?
        let url: URL
    }

    private struct Message: Equatable {
        let destination: Destination
        let text: String
        let photos: [Photo]
    }

    private(set) var projects: [ModelCatalog.Project] = []
    private(set) var threads: [ThreadItem] = []
    var destination: Destination?
    /// The project of a new thread, also while a thread is chosen.
    private(set) var project: ModelCatalog.Project?
    var text = ""
    var photos: [Photo] = []
    var link: Link?
    /// Why it cannot leave.
    private(set) var problem: Error?
    /// T3 takes it once: a second try has the same one, until the user changes something. A new thread has it too.
    private(set) var id = UUID().uuidString

    private var catalog: ModelCatalog?
    /// The last try can have arrived without its answer.
    private var lastTry: Message?
    private let client: CompanionClient
    /// See `AppSettings.newThreadModel`.
    private let newThreadModel: ModelChoice?
    private let sleep: (TimeInterval) async -> Void

    init(
        client: CompanionClient,
        newThreadModel: ModelChoice?,
        sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.client = client
        self.newThreadModel = newThreadModel
        self.sleep = sleep
    }

    /// Asks where it can go, until the companion answers.
    func load() async {
        while !Task.isCancelled {
            do {
                async let catalog = client.models()
                async let page = client.threads()
                let (models, list) = try await (catalog, page)
                (self.catalog, projects, threads, problem) = (models, models.projects, list.threads.filter { !$0.readOnly }, nil)
                if let first = projects.first { choose(first) }
                return
            } catch {
                problem = error
                guard canWorkLater(error) else { return }
            }
            await sleep(2)
        }
    }

    func choose(_ project: ModelCatalog.Project) {
        self.project = project
        destination = .newThread(project)
    }

    var isEmpty: Bool { photos.isEmpty && words.isEmpty }

    /// False when it could not leave: `problem` says why.
    func send() async -> Bool {
        guard let destination else { return false }
        let message = Message(destination: destination, text: words, photos: photos)
        if let lastTry, lastTry != message { id = UUID().uuidString }
        lastTry = message
        problem = nil
        do {
            let attachments = try await photos.attachments
            switch destination {
            case let .newThread(project):
                let model = newThreadModel.flatMap { catalog?.model(of: $0) == nil ? nil : $0 }
                try await client.startThread(
                    ThreadStart(id: id, projectId: project.id, text: words, attachments: attachments, model: model)
                )
            case let .thread(thread):
                try await client.send(
                    NewMessage(id: id, text: words, attachments: attachments, mode: .queue, model: nil, decisions: []),
                    to: thread.id
                )
            }
            return true
        } catch {
            problem = error
            return false
        }
    }

    /// The words of the user, then the page.
    private var words: String {
        let page = [link?.title, link?.url.absoluteString].compactMap { $0 }.joined(separator: "\n")
        return [text.trimmingCharacters(in: .whitespacesAndNewlines), page].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
