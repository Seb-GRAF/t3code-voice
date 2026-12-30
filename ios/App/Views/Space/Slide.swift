import SwiftUI
import UIKit

/// A movement between 0 and 1 that Core Animation carries, so that it stays smooth while the main
/// thread builds what it brings in. A finger can take it on its way.
@MainActor
final class Slide {
    /// One view that moves, and its values at 0 and at 1.
    struct Part {
        let view: UIView
        let path: String
        let start: CGFloat
        let end: CGFloat

        func value(at place: CGFloat) -> CGFloat { start + (end - start) * place }
    }

    var parts: [Part] = [] { didSet { put(at: target) } }
    private(set) var target: CGFloat = 0
    private var movement: (spring: SwiftUI.Spring, start: CGFloat, velocity: CGFloat, time: CFTimeInterval)?
    private var count = 0

    /// Without the end of the spring, which nobody sees.
    var isMoving: Bool { abs(shown - target) > 0.01 }

    /// Where it is on screen.
    var shown: CGFloat {
        guard movement != nil, let part = parts.first,
              let value = part.view.layer.presentation()?.value(forKeyPath: part.path) as? CGFloat else { return target }
        return (value - part.start) / (part.end - part.start)
    }

    /// Where the finger holds it.
    func put(at place: CGFloat) {
        (target, movement) = (place, nil)
        for part in parts {
            part.view.layer.removeAnimation(forKey: part.path)
            part.view.layer.setValue(part.value(at: place), forKeyPath: part.path)
        }
    }

    /// Without a velocity, it goes on with the one it has.
    func move(to end: CGFloat, spring: SwiftUI.Spring, velocity: CGFloat? = nil, onEnd: (() -> Void)? = nil) {
        let start = shown, velocity = velocity ?? self.velocity
        put(at: end)
        guard abs(end - start) > 0.001 else {
            onEnd?()
            return
        }
        movement = (spring, start, velocity, CACurrentMediaTime())
        count += 1
        let move = count
        CATransaction.begin()
        CATransaction.setCompletionBlock { [self] in
            guard move == count else { return }
            movement = nil
            tellPlaces()
            onEnd?()
        }
        for part in parts {
            let animation = CASpringAnimation(perceptualDuration: spring.duration, bounce: spring.bounce)
            animation.keyPath = part.path
            animation.fromValue = part.value(at: start)
            animation.toValue = part.value(at: end)
            animation.initialVelocity = velocity / (end - start)
            animation.duration = animation.settlingDuration
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            part.view.layer.add(animation, forKey: part.path)
        }
        CATransaction.commit()
    }

    /// SwiftUI only hears of a movement made by the view, not by its layer, and then lays out what is
    /// inside again. Once at the end is enough for VoiceOver and for the frames of the pictures.
    private func tellPlaces() {
        for part in parts {
            let place = part.view.transform
            part.view.transform = place.translatedBy(x: 0, y: 1)
            part.view.transform = place
        }
    }

    private var velocity: CGFloat {
        guard let movement else { return 0 }
        return movement.spring.velocity(
            target: target - movement.start,
            initialVelocity: movement.velocity,
            time: CACurrentMediaTime() - movement.time
        )
    }
}
