import Observation
import SwiftUI

/// Where the user is. The app is one space, not a stack of screens: the orb in the middle, the
/// threads that rise over it, and one thread that slides over the list. The orb and the bar at
/// the bottom belong to all of them.
@MainActor
@Observable
final class Space {
    /// 0 with the orb in the middle, 1 with the threads on screen and the orb in its dock.
    var rise: CGFloat = 0
    /// 0 with the list of threads, 1 with one thread over it.
    var depth: CGFloat = 0
    private(set) var thread: OpenThread?
    /// The thread being written, when there is one.
    var newThread: NewThread?
    /// 0 with the models in their chip, 1 with their panel open.
    var modelRise: CGFloat = 0
    /// Where that chip is on the screen.
    var modelChip = CGRect.zero
    var gallery: Gallery?
    /// The last message that left the orb, or came to it.
    var flight: OrbFlight?

    var callText = ""
    var search = ""
    /// The height of the bar at the bottom, which the lists leave free.
    var barHeight: CGFloat = 52

    /// Where the space is on screen, also in the middle of an animation: a finger takes it from there.
    @ObservationIgnored var shownRise: CGFloat = 0
    @ObservationIgnored var shownDepth: CGFloat = 0
    @ObservationIgnored var shownModelRise: CGFloat = 0
    /// How far a finger pulls the panel to put it back in the chip.
    @ObservationIgnored var modelPull: CGFloat = 1
    @ObservationIgnored var listIsAtTop = true

    /// What the text field writes to.
    enum Field { case assistant, search, thread, newThread }

    var field: Field {
        if newThread != nil { return .newThread }
        if rise < 0.5 { return .assistant }
        return depth < 0.5 ? .search : .thread
    }

    /// 0 with the orb in the middle, 1 with the orb in its dock.
    var dock: CGFloat { gallery != nil || newThread != nil ? 1 : rise }

    static let spring = Animation.spring(duration: 0.5, bounce: 0.14)

    func showOrb() {
        withAnimation(Self.spring) { rise = 0 }
    }

    func showThreads() {
        withAnimation(Self.spring) { rise = 1 }
    }

    func open(_ thread: OpenThread) {
        // From the orb, the thread itself rises, not the list first.
        if rise < 0.5 { depth = 1 }
        self.thread = thread
        withAnimation(Self.spring) { (rise, depth) = (1, 1) }
    }

    func closeThread() {
        withAnimation(Self.spring) { depth = 0 } completion: {
            if self.depth == 0 { self.thread = nil }
        }
    }

    func write(_ draft: NewThread) {
        withAnimation(Self.spring) { newThread = draft }
    }

    func closeWriting() {
        withAnimation(Self.spring) { (newThread, modelRise) = (nil, 0) }
    }

    func showModels(_ shown: Bool) {
        withAnimation(Self.spring) { modelRise = shown ? 1 : 0 }
    }

    // MARK: The finger

    enum Move {
        case rise
        case back
        case models
    }

    /// What a finger that starts to move here moves, or nil when it scrolls or selects.
    func move(from start: CGPoint, velocity: CGPoint, orb: CGRect) -> Move? {
        let vertical = abs(velocity.y) > abs(velocity.x)
        if modelRise > 0 { return vertical ? .models : nil }
        guard gallery == nil, newThread == nil else { return nil }
        if rise < 0.5 {
            // The ball follows a finger that pulls it, unless it is thrown.
            return vertical && velocity.y < (orb.contains(start) ? -900 : 0) ? .rise : nil
        }
        if vertical {
            if orb.insetBy(dx: -20, dy: -20).contains(start) { return .rise }
            return depth == 0 && listIsAtTop && velocity.y > 0 ? .rise : nil
        }
        return depth > 0.5 && velocity.x > 0 ? .back : nil
    }

    func take(_ move: Move) {
        switch move {
        case .rise: rise = shownRise
        case .back: depth = shownDepth
        case .models: modelRise = shownModelRise
        }
    }

    func release(_ move: Move, velocity: CGFloat) {
        switch move {
        case .rise:
            let target: CGFloat = rise + velocity * 0.2 > 0.5 ? 1 : 0
            withAnimation(Self.spring(from: rise, to: target, velocity: velocity)) { rise = target }
        case .back:
            let target: CGFloat = depth + velocity * 0.2 > 0.5 ? 1 : 0
            withAnimation(Self.spring(from: depth, to: target, velocity: velocity)) { depth = target } completion: {
                if self.depth == 0 { self.thread = nil }
            }
        case .models:
            let target: CGFloat = modelRise + velocity * 0.2 > 0.5 ? 1 : 0
            withAnimation(Self.spring(from: modelRise, to: target, velocity: velocity)) { modelRise = target }
        }
    }

    private static func spring(from: CGFloat, to: CGFloat, velocity: CGFloat) -> Animation {
        let distance = to - from
        return .interpolatingSpring(
            duration: 0.42,
            bounce: 0.12,
            initialVelocity: abs(distance) < 0.01 ? 0 : min(12, max(-12, velocity / distance))
        )
    }
}

/// A thread before it starts.
struct NewThread {
    var project: ModelCatalog.Project
    /// Nil is the project's own model, else T3's.
    var model: ModelChoice?
    var text = ""
}

/// The pictures of a thread on the whole screen.
struct Gallery: Equatable {
    let pictures: [Picture]
    var current: PictureSource
    /// Where the picture was in the conversation: it grows from there and goes back.
    let origin: CGRect
}

/// The size of the screen, and where the orb goes in it.
struct SpaceLayout: Equatable {
    /// The whole screen.
    let size: CGSize
    let top: CGFloat
    /// The home indicator, or the keyboard.
    let bottom: CGFloat

    static let bar: CGFloat = 52
    static let edge: CGFloat = 16

    var keyboard: Bool { bottom > 100 }

    /// From the bottom of the screen to the bar.
    var barBottom: CGFloat { keyboard ? bottom + 10 : max(bottom - 8, 14) }

    func barTop(_ height: CGFloat) -> CGFloat { size.height - barBottom - height }

    func orb(dock: CGFloat, inCall: Bool) -> CGRect {
        let full = min(size.width * 0.64, size.height * 0.29)
        // How far the keyboard is up, also while a finger pulls it down.
        let typing = min(1, max(0, (bottom - 40) / 240))
        let home = full * (1 - 0.44 * typing)
        let restY = size.height * (inCall ? 0.29 : 0.31)
        let homeY = restY + (top + 44 + home / 2 - restY) * typing
        let diameter = home + (50 - home) * dock
        let x = size.width / 2 + (size.width / 2 - Self.edge - Self.bar / 2) * dock
        let y = homeY + (size.height - barBottom - Self.bar / 2 - homeY) * dock
        return CGRect(x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
    }
}
