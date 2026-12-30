import Observation
import SwiftUI

/// Where the user is. The app is one space, not a stack of screens: the orb in the middle, the
/// threads that rise over it, and one thread that slides over the list. The orb and the bar at
/// the bottom belong to all of them.
@MainActor
@Observable
final class Space {
    /// 0 with the orb in the middle, 1 with the threads on screen and the orb in its dock.
    private(set) var rise: CGFloat = 0
    /// It stays there once closed, so that it opens again as it was.
    private(set) var thread: OpenThread?
    /// The thread is over the list, or on its way.
    private(set) var showsThread = false
    /// A thread rises over the orb, which has not moved yet.
    private(set) var coversOrb = false
    /// The thread being written, while its page is open.
    var newThread: NewThread? {
        get { writesThread ? store.newThread : nil }
        set { store.newThread = newValue }
    }
    private var writesThread = false
    /// All that waits for the user, one card after the other, in the place of the orb.
    private(set) var decisions: DecisionStack?
    /// How far a finger pulls the card on screen to the side.
    private(set) var cardPull: CGFloat = 0
    /// Where the user was when the decisions came.
    @ObservationIgnored private var cameFromList = false
    /// The thread that opened from a card, and goes back to it.
    private var threadOfCard: OpenThread?
    /// 0 with the models in their chip, 1 with their panel open.
    var modelRise: CGFloat = 0 { didSet { choosesModel = modelRise > 0 } }
    private(set) var choosesModel = false
    /// Where that chip is on the screen, and whether a finger is on it.
    var modelChip = CGRect.zero
    var pressesModelChip = false
    var gallery: Gallery?
    /// The last message that left the orb, or came to it.
    var flight: OrbFlight?

    var callText = ""
    var search = ""
    /// The screen, with the keyboard, for the list and the pages.
    var layout = SpaceLayout(size: .zero, top: 0, bottom: 0)
    /// The height of the bar at the bottom, which the lists leave free.
    var barHeight: CGFloat = 52

    /// The sheet of the threads, from under the screen to its place. `rise` follows it.
    @ObservationIgnored let sheet = Slide()
    /// The open thread, from the right of the list to its place over it.
    @ObservationIgnored let page = Slide()
    @ObservationIgnored weak var pages: SheetController?
    /// Where the panel is on screen, also in the middle of an animation: a finger takes it from there.
    @ObservationIgnored var shownModelRise: CGFloat = 0
    /// How far a finger pulls the panel to put it back in the chip.
    @ObservationIgnored var modelPull: CGFloat = 1
    @ObservationIgnored var listIsAtTop = true
    /// Nothing waits for the user and there is no call: the orb has the middle of the screen.
    var isAlone = false
    /// The user went back in what was said during the call.
    @ObservationIgnored var readsBack = false
    @ObservationIgnored var listScrolls = false

    private let store: ThreadStore

    init(store: ThreadStore) {
        self.store = store
    }

    /// What the text field writes to.
    enum Field { case assistant, search, thread, newThread, decision }

    var field: Field {
        if newThread != nil { return .newThread }
        if rise < 0.5 { return decisions == nil ? .assistant : .decision }
        return showsThread ? .thread : .search
    }

    /// The thread that gets the text of the field.
    var recipient: OpenThread? {
        switch field {
        case .thread: thread
        case .decision: decisions?.cards.first?.thread
        case .assistant, .search, .newThread: nil
        }
    }

    /// 0 with the orb in the middle, 1 with the orb in its dock.
    var dock: CGFloat { gallery != nil || newThread != nil || decisions != nil ? 1 : rise }

    var isMoving: Bool { sheet.isMoving || page.isMoving || listScrolls || shownModelRise != 0 }

    static let spring = Animation.spring(slide)
    private static let slide = SwiftUI.Spring(duration: 0.5, bounce: 0.14)

    func showOrb() {
        if decisions != nil { return closeDecisions() }
        lowerSheet()
    }

    private func lowerSheet() {
        sheet.move(to: 0, spring: Self.slide)
        afterSlideLeaves { withAnimation(Self.spring) { self.rise = 0 } }
    }

    func showThreads() {
        sheet.move(to: 1, spring: Self.slide)
        afterSlideLeaves { withAnimation(Self.spring) { self.rise = 1 } }
    }

    func open(_ thread: OpenThread) {
        if decisions != nil, rise < 0.5 {
            // Over the card, without the list under it.
            threadOfCard = thread
            pages?.showsList = false
            sheet.put(at: 1)
            pages?.show(thread, over: nil, at: 0)
        } else if rise < 0.5 {
            // From the orb, the thread itself rises, not the list first.
            pages?.show(thread, over: nil, at: 1)
            page.put(at: 1)
            coversOrb = true
        } else {
            pages?.show(thread, over: showsThread ? self.thread : nil, at: 0)
        }
        sheet.move(to: 1, spring: Self.slide)
        page.move(to: 1, spring: Self.slide)
        afterSlideLeaves {
            self.thread = thread
            self.pages?.build(thread)
            self.pages?.view.layoutIfNeeded()
            CATransaction.flush()
            withAnimation(Self.spring) { (self.showsThread, self.rise, self.coversOrb) = (true, 1, false) }
        }
    }

    /// Reads the threads in sight and builds their pages, one after the other and only while nothing
    /// moves, so that a thread has its text from the first frame.
    func prepareThreads(of store: ThreadStore, during session: VoiceSessionController) async {
        var wasInCall = session.state != .idle
        while !Task.isCancelled {
            // The bar changes with the call, and the pages with it: first the call takes its place.
            if (session.state != .idle) != wasInCall {
                wasInCall.toggle()
                try? await Task.sleep(for: .seconds(1.5))
            }
            let open = showsThread ? thread?.id : nil
            pages?.bar = SpaceLayout.bar + (session.state == .idle ? 0 : SpaceLayout.strip + SpaceLayout.gap)
            // While the orb opens for a call, they are only read.
            // A page takes longer than a frame: from the orb, it waits for a silence in the call.
            let isBusy = isMoving || rise < 0.5 && decisions == nil && session.captions.speaker != nil
            let next = isBusy ? nil : store.nextToPrepare(besides: open) {
                session.state == .connecting || pages?.isReady($0) == true
            }
            if let next {
                await store.readAhead(next)
                if !isMoving, session.state != .connecting {
                    pages?.makeRoom(onScreen: store.onScreen)
                    pages?.build(store.open(next.id))
                }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// From a subagent, back to the one it works for.
    func closeThread() {
        guard let thread else { return }
        goBack(to: origin(of: thread))
    }

    /// The thread that is under this one. Nil is the list, or the card it opened from.
    func origin(of thread: OpenThread) -> OpenThread? {
        decisions != nil && threadOfCard === thread ? nil : thread.parent
    }

    /// Nil is the list, or the card on screen.
    func goBack(to under: OpenThread?) {
        uncover(under)
        page.move(to: 0, spring: Self.slide, onEnd: putSheetAway)
        afterSlideLeaves { withAnimation(Self.spring) { self.arrive(at: 0) } }
    }

    /// Puts what the open thread goes back to under it, where nobody sees it.
    private func uncover(_ under: OpenThread?) {
        guard let thread, let pages, pages.front !== thread || pages.under !== under else { return }
        if let under { pages.build(under) }
        pages.show(thread, over: under, at: 1)
    }

    private func arrive(at place: CGFloat) {
        if let thread = place == 1 ? pages?.front : pages?.under {
            (self.thread, showsThread) = (thread, true)
        } else {
            showsThread = false
        }
        if pages?.showsList == false { rise = showsThread ? 1 : 0 }
    }

    /// Once the thread that was over a card has left, the sheet is empty.
    private func putSheetAway() {
        guard let pages, !pages.showsList, page.target == 0 else { return }
        sheet.put(at: 0)
        pages.showsList = true
    }

    func openDecisions(_ stack: DecisionStack) {
        cameFromList = rise > 0.5
        withAnimation(cameFromList ? nil : Self.spring) { decisions = stack }
        if cameFromList { lowerSheet() }
    }

    func closeDecisions() {
        guard cameFromList else { return withAnimation(Self.spring) { decisions = nil } }
        // The list comes back over them.
        sheet.move(to: 1, spring: Self.slide) { self.decisions = nil }
        afterSlideLeaves { withAnimation(Self.spring) { self.rise = 1 } }
    }

    /// Puts the card on screen under the others.
    func putOffCard() {
        withAnimation(Self.spring) {
            decisions?.putOff(toRight: cardPull > 0)
            cardPull = 0
        }
    }

    /// To build what a slide brings in takes longer than a frame: the slide does not wait for it.
    private func afterSlideLeaves(_ change: @escaping () -> Void) {
        Task {
            CATransaction.flush()
            change()
        }
    }

    /// Opens the new thread, with what the user already wrote.
    func writeThread(in project: ModelCatalog.Project, adding photos: [Photo] = []) {
        withAnimation(Self.spring) {
            var draft = store.newThread ?? NewThread(project: project)
            draft.photos += photos
            (store.newThread, writesThread) = (draft, true)
        }
    }

    func closeWriting() {
        withAnimation(Self.spring) { (writesThread, modelRise) = (false, 0) }
        if store.newThread?.isEmpty == true { store.newThread = nil }
    }

    func showModels(_ shown: Bool) {
        withAnimation(shown ? .spring(duration: 0.38, bounce: 0.2) : .spring(duration: 0.32, bounce: 0)) { modelRise = shown ? 1 : 0 }
    }

    // MARK: The finger

    enum Move {
        case rise
        case back
        case models
        case card
    }

    /// What a finger that starts to move here moves, or nil when it scrolls or selects.
    func move(from start: CGPoint, velocity: CGPoint, orb: CGRect) -> Move? {
        let vertical = abs(velocity.y) > abs(velocity.x)
        if modelRise > 0 { return vertical ? .models : nil }
        guard gallery == nil, newThread == nil else { return nil }
        if decisions != nil, rise < 0.5 { return vertical || decisions?.cards.isEmpty != false ? nil : .card }
        if vertical, pages?.showsList == false { return nil }
        if vertical, sheet.isMoving { return .rise }
        if rise < 0.5 {
            guard !readsBack else { return nil }
            // The ball follows a finger that pulls it, unless it is thrown.
            return vertical && velocity.y < (orb.contains(start) ? -900 : 0) ? .rise : nil
        }
        if vertical {
            if orb.insetBy(dx: -20, dy: -20).contains(start) { return .rise }
            return !showsThread && listIsAtTop && velocity.y > 0 ? .rise : nil
        }
        return page.isMoving || showsThread && velocity.x > 0 ? .back : nil
    }

    /// Where the finger takes it, also on its way.
    func take(_ move: Move) -> CGFloat {
        if move == .back, !page.isMoving { uncover(thread.flatMap(origin)) }
        let place = switch move {
        case .rise: sheet.shown
        case .back: page.shown
        case .models: shownModelRise
        case .card: cardPull
        }
        follow(move, to: place)
        return place
    }

    func follow(_ move: Move, to place: CGFloat) {
        switch move {
        case .rise:
            sheet.put(at: place)
            rise = place
        case .back: page.put(at: place)
        case .models: modelRise = place
        case .card: cardPull = place
        }
    }

    func release(_ move: Move, velocity: CGFloat) {
        if move == .card {
            if putsOff(cardPull + velocity * 0.15) { putOffCard() } else { withAnimation(Self.spring) { cardPull = 0 } }
            return
        }
        let place = switch move {
        case .rise: sheet.target
        case .back: page.target
        case .models, .card: modelRise
        }
        let target: CGFloat = place + velocity * 0.2 > 0.5 ? 1 : 0
        let spring = SwiftUI.Spring(duration: move == .models ? 0.34 : 0.42, bounce: 0.12), distance = target - place
        let start = abs(distance) < 0.01 ? 0 : min(12, max(-12, velocity / distance))
        switch move {
        case .rise:
            sheet.move(to: target, spring: spring, velocity: start * distance)
            afterSlideLeaves { withAnimation(.interpolatingSpring(spring, initialVelocity: start)) { self.rise = target } }
        case .back:
            page.move(to: target, spring: spring, velocity: start * distance, onEnd: putSheetAway)
            afterSlideLeaves { withAnimation(Self.spring) { self.arrive(at: target) } }
        case .models, .card:
            withAnimation(.interpolatingSpring(spring, initialVelocity: start)) { modelRise = target }
        }
    }

    /// The finger has gone far enough to put the card off.
    func putsOff(_ pull: CGFloat) -> Bool { abs(pull) > layout.size.width * 0.3 }
}

/// The pictures of a thread on the whole screen.
struct Gallery: Equatable {
    let pictures: [Picture]
    var current: PictureSource
    /// Where the picture was in the conversation: it grows from there and goes back.
    var origin: CGRect
}

/// The size of the screen, and where the orb goes in it.
struct SpaceLayout: Equatable {
    /// The whole screen.
    let size: CGSize
    let top: CGFloat
    /// The home indicator, or the keyboard.
    let bottom: CGFloat

    static let bar: CGFloat = 52
    /// What is said during a call, over the bar.
    static let strip: CGFloat = 44
    /// Between the shapes of the bar.
    static let gap: CGFloat = 10
    static let edge: CGFloat = 16

    var keyboard: Bool { bottom > 100 }

    /// From the bottom of the screen to the bar.
    var barBottom: CGFloat { keyboard ? bottom + 10 : max(bottom - 8, 14) }

    func barTop(_ height: CGFloat) -> CGFloat { size.height - barBottom - height }

    /// Alone on the screen, it is in the middle. It is higher when there is something to read under it.
    func orb(dock: CGFloat, isAlone: Bool) -> CGRect {
        let full = min(size.width * 0.60, size.height * 0.29)
        // How far the keyboard is up, also while a finger pulls it down.
        let typing = min(1, max(0, (bottom - 40) / 240))
        let home = full * (1 - 0.44 * typing)
        let restY = size.height * (isAlone ? 0.40 : 0.31)
        let homeY = restY + (top + 44 + home / 2 - restY) * typing
        let diameter = home + (50 - home) * dock
        let x = size.width / 2 + (size.width / 2 - Self.edge - Self.bar / 2) * dock
        let y = homeY + (size.height - barBottom - Self.bar / 2 - homeY) * dock
        return CGRect(x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
    }
}
