import SwiftUI
import UIKit

/// One picture that the user zooms with two fingers or two taps, and pulls away up or down.
struct PicturePage: View {
    @Environment(\.pictures) private var pictures
    let source: PictureSource
    let margins: UIEdgeInsets
    let onTap: () -> Void
    let onPull: (CGSize) -> Void
    let onRelease: (CGFloat) -> Void
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                ZoomView(image: image, margins: margins, onTap: onTap, onPull: onPull, onRelease: onRelease)
            } else {
                ProgressView()
            }
        }
        .ignoresSafeArea()
        .task(id: source) { image = await pictures?.picture(source, maxPixels: 6000) }
    }
}

private struct ZoomView: UIViewRepresentable {
    let image: UIImage
    let margins: UIEdgeInsets
    let onTap: () -> Void
    let onPull: (CGSize) -> Void
    let onRelease: (CGFloat) -> Void

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView() }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.contentInset = margins
        view.show(image)
        view.onTap = onTap
        view.onPull = onPull
        view.onRelease = onRelease
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    var onTap: () -> Void = {}
    var onPull: (CGSize) -> Void = { _ in }
    var onRelease: (CGFloat) -> Void = { _ in }
    private let picture = UIImageView()
    private var laidOutSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        decelerationRate = .fast
        addSubview(picture)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)
        let pull = UIPanGestureRecognizer(target: self, action: #selector(pulled(_:)))
        pull.delegate = self
        addGestureRecognizer(pull)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        picture.image = image
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOutSize, let size = picture.image?.size {
            laidOutSize = bounds.size
            zoomScale = 1
            let fit = min(bounds.width / size.width, free / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
            contentSize = picture.frame.size
            contentOffset = CGPoint(x: 0, y: -contentInset.top)
            // A long page must become readable: at least as wide as the screen.
            maximumZoomScale = max(4, bounds.width / picture.frame.width * 2)
        }
        center()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    /// The height between the margins.
    private var free: CGFloat { bounds.height - contentInset.top - contentInset.bottom }

    private func center() {
        picture.center = CGPoint(
            x: max(contentSize.width, bounds.width) / 2,
            y: max(contentSize.height, free) / 2
        )
    }

    @objc private func tapped() { onTap() }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard zoomScale == 1 else { return setZoomScale(1, animated: true) }
        let scale = max(2.5, bounds.width / picture.frame.width)
        let point = tap.location(in: picture)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    @objc private func pulled(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: window)
        switch pan.state {
        case .changed: onPull(CGSize(width: translation.x, height: translation.y))
        case .ended, .cancelled: onRelease(pan.velocity(in: window).y)
        default: break
        }
    }
}

extension ZoomScrollView: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer, pan !== panGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(recognizer)
        }
        let velocity = pan.velocity(in: self)
        return zoomScale == 1 && abs(velocity.y) > abs(velocity.x)
    }
}
