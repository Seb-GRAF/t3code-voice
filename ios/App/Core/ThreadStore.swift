import Foundation
import Observation

/// Whether a screen follows the companion's changes.
enum FollowStatus: Equatable {
    case loading
    case live
    /// Why it does not follow them now. It tries again by itself.
    case lost(String)
}

/// The threads of T3 kept up to date, and the models and projects to start one with.
@MainActor
@Observable
final class ThreadStore {
    /// Newest first, as the companion sends them.
    private(set) var threads: [ThreadItem] = []
    private(set) var status = FollowStatus.loading
    /// During a call, the thread the assistant just acted on or talks about.
    private(set) var focus: ThreadFocus?
    /// During a call, the last thread the assistant sent something to.
    private(set) var sentByVoice: String?
    /// How many requests reached a thread, said or written.
    var sentCount = 0
    /// The last thread whose agent finished, or stopped to ask something.
    private(set) var news: ThreadItem?
    /// What the search finds in all the threads. Nil when nothing is searched.
    private(set) var found: [ThreadItem]?
    /// The user asked to reach the Mac again, and it did not answer yet.
    private(set) var isSearching = false
    private(set) var retries = 0
    /// What the last action could not do, to say once.
    var problem: String?
    /// Where a notification or a link leads, once the list says how that thread is now.
    var destination: ThreadLink?
    private var link: ThreadLink?
    /// The app opened on a thread and not for a call, until it leaves the screen.
    private(set) var cameByLink = false
    /// The threads the user can see in a list, and may open next.
    @ObservationIgnored var onScreen: Set<String> = []
    /// The one that fills the screen, as a page or as a card.
    @ObservationIgnored var shown: String?

    private var older: String?
    private var loadedCatalog: ModelCatalog?
    private var loadsOlder = false
    /// The thread that the last try could not start.
    private var lastStart: ThreadStart?
    /// Kept for as long as the app runs: a thread opens at once the second time, with the text
    /// the user was writing.
    private var opened: [String: OpenThread] = [:]
    /// The threads read before the user opens them: how recent each was then, and when it was.
    private var readAhead: [String: (updatedAt: Date, time: Date)] = [:]

    private let client: CompanionClient
    private let authenticator: Authenticator
    private let settings: AppSettings
    /// The companion refused this iPhone: only pairing again helps.
    private let onUnauthorized: @MainActor () async -> Void
    let sleep: (TimeInterval) async -> Void
    let now: () -> Date

    init(
        client: CompanionClient,
        authenticator: Authenticator,
        settings: AppSettings,
        onUnauthorized: @escaping @MainActor () async -> Void,
        sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        now: @escaping () -> Date = Date.init
    ) {
        self.client = client
        self.authenticator = authenticator
        self.settings = settings
        self.onUnauthorized = onUnauthorized
        self.sleep = sleep
        self.now = now
    }

    /// The user's own model for new threads replaces each project's.
    var catalog: ModelCatalog? {
        guard let loadedCatalog, let model = newThreadModel else { return loadedCatalog }
        return ModelCatalog(
            agents: loadedCatalog.agents,
            projects: loadedCatalog.projects.map { .init(id: $0.id, title: $0.title, defaultModel: model) },
            defaultModel: loadedCatalog.defaultModel
        )
    }

    /// Nil also when T3 no longer offers the model the user chose.
    var newThreadModel: ModelChoice? {
        guard let model = settings.newThreadModel, loadedCatalog?.model(of: model) != nil else { return nil }
        return model
    }

    var focusedThread: ThreadItem? {
        threads.first { $0.id == focus?.threadId }
    }

    var isLost: Bool {
        if case .lost = status { true } else { false }
    }

    /// The threads and the subagents that stopped until the user answers, in the order of the list.
    var waiting: [Waiting] { threads.flatMap(\.waiting) }

    struct Waiting: Equatable, Identifiable {
        let thread: ThreadItem
        let agent: Subagent?
        var id: String { agent?.id ?? thread.id }
    }

    func thread(_ id: String) -> ThreadItem? {
        threads.first { $0.id == id }
    }

    /// Follows the threads until the task is cancelled, when the app leaves the screen.
    func follow() async {
        var delay = 1.0
        while !Task.isCancelled {
            do {
                // First, so that no change is missed while the list loads.
                let events = try await client.listEvents()
                let page = try await client.threads()
                (threads, older) = (page.threads, page.older)
                (status, isSearching, delay) = (.live, false, 1)
                if let link { (destination, self.link) = (link, nil) }
                loadedCatalog = try await client.models()
                for try await event in events { apply(event) }
            } catch {
                guard !Task.isCancelled else { return }
                if await isRefused(error) { return }
                (status, isSearching) = (.lost(companionMessage(for: error)), false)
            }
            await sleep(delay)
            delay = min(delay * 2, 15)
        }
    }

    /// Does not wait for the next try.
    func retry() async {
        isSearching = true
        // A Mac that refuses at once would leave the tap without an answer.
        await sleep(0.8)
        retries += 1
    }

    /// A notification or a link opens the app on a thread. The list can be hours old: it is read
    /// again first.
    func open(_ link: ThreadLink) {
        (self.link, cameByLink) = (link, true)
        retries += 1
    }

    /// The app is no longer on screen: its icon can open it next.
    func leave() {
        (link, cameByLink) = (nil, false)
    }

    /// Another companion can be paired next: nothing of this one stays.
    func forget() {
        (threads, older, status, loadedCatalog, focus, news, found) = ([], nil, .loading, nil, nil, nil, nil)
        (opened, readAhead) = ([:], [:])
        settings.alertsPausedUntil = nil
    }

    func apply(_ event: ListEvent) {
        switch event {
        case let .thread(thread):
            if self.thread(thread.id)?.state == .running, thread.state != .running { news = thread }
            threads.removeAll { $0.id == thread.id }
            threads.insert(thread, at: threads.firstIndex { $0.updatedAt < thread.updatedAt } ?? threads.endIndex)
        case let .removed(id):
            threads.removeAll { $0.id == id }
        case let .focus(focus):
            self.focus = focus
            guard ["launched", "message_sent", "answered"].contains(focus.reason) else { return }
            sentCount += 1
            sentByVoice = focus.threadId
        }
    }

    /// The call is over: the assistant talks about nothing any more.
    func clearFocus() {
        (focus, sentByVoice) = (nil, nil)
    }

    func loadOlder() async {
        guard let older, !loadsOlder else { return }
        loadsOlder = true
        defer { loadsOlder = false }
        guard let page = try? await client.threads(before: older) else { return }
        let known = Set(threads.map(\.id))
        threads += page.threads.filter { !known.contains($0.id) }
        self.older = page.older
    }

    /// Shows at once what the loaded threads hold, then what the companion finds in all of them.
    func search(_ text: String) async {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            found = nil
            return
        }
        found = threads.filter {
            $0.title.localizedStandardContains(words) || $0.project?.title.localizedStandardContains(words) == true
        }
        // The user is still typing: the next key cancels this search.
        await sleep(0.25)
        guard !Task.isCancelled, let page = try? await client.threads(search: words), !Task.isCancelled else { return }
        found = page.threads
    }

    /// A message of the user has not left yet.
    var isSending: Bool {
        opened.values.contains { $0.outgoing.contains(where: \.leavesAlone) }
    }

    /// A message of the user waits in this thread, and is lost when the app closes.
    func hasWaitingMessage(_ id: String) -> Bool {
        opened[id]?.outgoing.contains { $0.delay != nil } == true
    }

    func open(_ id: String) -> OpenThread {
        if let thread = opened[id] { return thread }
        let thread = OpenThread(id: id, item: thread(id), client: client, authenticator: authenticator, store: self)
        opened[id] = thread
        return thread
    }

    func open(_ agent: Subagent, of item: ThreadItem) -> OpenThread {
        if let thread = opened[agent.id] { return thread }
        let thread = OpenThread(
            id: agent.id,
            item: item.item(of: agent),
            parent: item.agents.first { $0.id == agent.parentId }.map { open($0, of: item) } ?? open(item.id),
            startedAt: agent.startedAt,
            client: client,
            authenticator: authenticator,
            store: self
        )
        opened[agent.id] = thread
        return thread
    }

    func open(_ waiting: Waiting) -> OpenThread {
        if let agent = waiting.agent { open(agent, of: waiting.thread) } else { open(waiting.id) }
    }

    /// The first thread or subagent in sight that has no page yet, or whose page is old. The one the
    /// user reads follows its own events.
    func nextToPrepare(besides shown: String?, now: Date = Date(), isReady: (String) -> Bool) -> ThreadItem? {
        func isNext(_ item: ThreadItem) -> Bool {
            onScreen.contains(item.id) && item.id != shown && (!isReady(item.id) || needsReading(item, now: now))
        }
        for thread in threads {
            if isNext(thread) { return thread }
            guard let agent = thread.agents.first(where: { isNext(thread.item(of: $0)) }) else { continue }
            _ = open(agent, of: thread)
            return thread.item(of: agent)
        }
        return nil
    }

    /// Reads a thread as it is now, before the user opens it.
    func readAhead(_ thread: ThreadItem, now: Date = Date()) async {
        guard needsReading(thread, now: now) else { return }
        try? await open(thread.id).read()
        // Also when it could not be read: the next one has its turn.
        readAhead[thread.id] = (thread.updatedAt, now)
    }

    /// A running thread changes all the time: its page can be half a minute old.
    private func needsReading(_ thread: ThreadItem, now: Date) -> Bool {
        guard let read = readAhead[thread.id] else { return true }
        return read.updatedAt < thread.updatedAt && (thread.state != .running || read.time + 30 < now)
    }

    /// The id of the new thread, or nil when it could not start.
    func start(in project: ModelCatalog.Project, text: String, photos: [Photo], model: ModelChoice?) async -> String? {
        var id: String?
        await attempt {
            var start = ThreadStart(
                id: lastStart?.id ?? "",
                projectId: project.id,
                text: text,
                attachments: try await photos.attachments,
                model: model ?? newThreadModel
            )
            // The last try can have started this thread without its answer: only another one has another id.
            if start != lastStart { start.id = UUID().uuidString }
            lastStart = start
            try await client.startThread(start)
            (id, lastStart) = (start.id, nil)
            sentCount += 1
        }
        return id
    }

    /// A photo that the user took, chose or pasted. It leaves already.
    func photo(read: @escaping () async -> Data?) -> Photo {
        Photo(read: read, client: client, sleep: sleep)
    }

    func settle(_ id: String) async {
        await attempt { try await client.settle(id) }
    }

    func stop(_ id: String) async {
        await attempt { try await client.stop(id) }
    }

    /// No alert comes before `end`. Nil ends the pause. False when the Mac did not hear it: nothing changed.
    func pauseAlerts(until end: Date?) async -> Bool {
        do {
            try await client.pauseAlerts(until: end ?? now())
            settings.alertsPausedUntil = end
            return true
        } catch {
            _ = await isRefused(error)
            return false
        }
    }

    /// True when it worked. Otherwise `problem` says why.
    @discardableResult
    func attempt(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            return true
        } catch {
            if !Task.isCancelled { await tell(error) }
            return false
        }
    }

    func tell(_ error: Error) async {
        if await !isRefused(error) { problem = companionMessage(for: error) }
    }

    func isRefused(_ error: Error) async -> Bool {
        guard let error = error as? CompanionError, error == .unauthorized || error == .notPaired else { return false }
        await onUnauthorized()
        return true
    }
}

extension ThreadItem {
    var waiting: [ThreadStore.Waiting] {
        (state.waitsForUser ? [.init(thread: self, agent: nil)] : [])
            + agentRows.map(\.agent).filter(\.state.waitsForUser).map { .init(thread: self, agent: $0) }
    }
}
