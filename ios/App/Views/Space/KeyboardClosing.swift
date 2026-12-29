import SwiftUI
import UIKit

/// A tap outside the text field closes the keyboard.
struct TapAway: UIGestureRecognizerRepresentable {
    let space: Space
    /// From the header to the bar. Nil without a keyboard.
    let area: ClosedRange<CGFloat>?
    /// What is under the finger does not get the tap.
    let isAlone: Bool
    let onTap: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.delegate = context.coordinator
        context.coordinator.space = space
        return tap
    }

    func updateUIGestureRecognizer(_ recognizer: UITapGestureRecognizer, context: Context) {
        recognizer.cancelsTouchesInView = isAlone
        (context.coordinator.area, context.coordinator.isAlone) = (area, isAlone)
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { onTap() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var space: Space?
        var area: ClosedRange<CGFloat>?
        var isAlone = true

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            space?.modelRise == 0 && area?.contains(touch.location(in: recognizer.view).y) == true
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            !isAlone
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            // A list still scrolls at once.
            isAlone && !(other is UIPanGestureRecognizer)
        }
    }
}

/// Pulls the keyboard down with the finger where no list does it: on the home screen, on a new
/// thread, and from the bar. Only a scroll view may do that, so this one lends its gesture.
struct KeyboardPull: UIViewRepresentable {
    let space: Space

    func makeUIView(context: Context) -> PullView { PullView(space: space) }
    func updateUIView(_ view: PullView, context: Context) {}

    final class PullView: UIScrollView {
        private let space: Space

        init(space: Space) {
            self.space = space
            super.init(frame: .zero)
            keyboardDismissMode = .interactive
            alwaysBounceVertical = true
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.addGestureRecognizer(panGestureRecognizer)
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let window, recognizer == panGestureRecognizer, space.modelRise == 0 else { return false }
            let velocity = panGestureRecognizer.velocity(in: window)
            guard velocity.y > abs(velocity.x) else { return false }
            var view = window.hitTest(panGestureRecognizer.location(in: window), with: nil)
            while let current = view {
                // A long text scrolls back to its first line before.
                if let scroll = current as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.height > scroll.bounds.height + 1 {
                    return scroll is UITextView && scroll.contentOffset.y <= 0
                }
                view = current.superview
            }
            return true
        }
    }
}
