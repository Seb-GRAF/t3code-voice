import SwiftUI
import UIKit

/// The one gesture that moves the space: up to the threads, down to the orb, right to go back,
/// down to put the models away.
/// Lists wait for it, and it gives up at once when the movement is theirs.
struct SpaceDrag: UIGestureRecognizerRepresentable {
    let space: Space
    let layout: SpaceLayout
    let orb: CGRect
    /// The finger is on the orb to talk: a thumb that drifts must not close the microphone.
    let isHeld: Bool
    let writing: Bool

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.drag = self
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard let move = context.coordinator.move else { return }
        let translation = recognizer.translation(in: recognizer.view)
        let velocity = recognizer.velocity(in: recognizer.view)
        // The list follows the finger up; the orb follows it from its dock to the middle.
        let height = layout.size.height * 0.62
        switch recognizer.state {
        case .began:
            space.take(move)
            context.coordinator.start = switch move {
            case .rise: space.rise
            case .back: space.depth
            case .models: space.modelRise
            }
        case .changed:
            let start = context.coordinator.start
            switch move {
            case .rise: space.rise = Self.held(start - context.coordinator.direction * translation.y / height)
            case .back: space.depth = Self.held(start - translation.x / layout.size.width)
            case .models: space.modelRise = Self.held(start - translation.y / space.modelPull)
            }
        case .ended, .cancelled, .failed:
            let speed = switch move {
            case .rise: -context.coordinator.direction * velocity.y / height
            case .back: -velocity.x / layout.size.width
            case .models: -velocity.y / space.modelPull
            }
            space.release(move, velocity: speed)
        default: break
        }
    }

    /// Past its ends, the space resists.
    private static func held(_ value: CGFloat) -> CGFloat {
        if value < 0 { return value * 0.25 }
        return value > 1 ? 1 + (value - 1) * 0.12 : value
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var drag: SpaceDrag?
        var move: Space.Move?
        var start: CGFloat = 0
        /// -1 when the finger takes the orb out of its dock: up brings it back to the middle.
        var direction: CGFloat = 1

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view, let drag, !drag.isHeld else { return false }
            let point = pan.location(in: view), velocity = pan.velocity(in: view), moved = pan.translation(in: view)
            let start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
            // Down closes the keyboard first.
            if drag.writing, drag.space.modelRise == 0, velocity.y > abs(velocity.x) { return false }
            move = drag.space.move(from: start, velocity: velocity, orb: drag.orb)
            guard move != nil else { return false }
            if move == .back, scrolls(view.hitTest(start, with: nil), \.width) { return false }
            if move == .models, scrolls(view.hitTest(start, with: nil), \.height) { return false }
            direction = drag.space.rise > 0.5 && velocity.y < 0 ? -1 : 1
            return true
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        /// A wide table or line of code keeps the finger, and so does a long list of models.
        private func scrolls(_ view: UIView?, _ side: KeyPath<CGSize, CGFloat>) -> Bool {
            var view = view
            while let current = view {
                if let scroll = current as? UIScrollView, scroll.contentSize[keyPath: side] > scroll.bounds.size[keyPath: side] + 1 { return true }
                view = current.superview
            }
            return false
        }
    }
}

/// Brings a view in from `distance` away, and tells how far it is at each frame, also in the
/// middle of an animation.
struct SlideIn: ViewModifier, Animatable {
    /// 0 away, 1 in place.
    var animatableData: CGFloat
    let distance: CGSize
    let onMove: (CGFloat) -> Void

    func body(content: Content) -> some View {
        onMove(animatableData)
        return content.offset(x: (1 - animatableData) * distance.width, y: (1 - animatableData) * distance.height)
    }
}
