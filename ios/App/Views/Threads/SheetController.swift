import SwiftUI
import UIKit

/// The sheet of the threads: the list, and the pages of the threads over it. Each is built and
/// updated apart from the rest of the screen, and Core Animation moves them.
struct Sheet: UIViewControllerRepresentable {
    let space: Space
    let layout: SpaceLayout
    let list: AnyView
    let page: (OpenThread, _ bar: CGFloat) -> AnyView

    func makeUIViewController(context: Context) -> SheetController {
        space.layout = layout
        return SheetController(space: space, list: list, page: page)
    }

    func updateUIViewController(_ sheet: SheetController, context: Context) {
        guard space.layout != layout else { return }
        space.layout = layout
        // Now, inside the animation of the keyboard: the list and the page move with it.
        sheet.view.layoutIfNeeded()
    }
}

final class SheetController: UIViewController {
    /// A sheet of paper, empty until its thread is built.
    private final class Page {
        let thread: OpenThread
        let paper = UIView()
        /// The height of the bar it was built for.
        var bar: CGFloat = 0
        var host: UIHostingController<AnyView>?

        init(thread: OpenThread) {
            self.thread = thread
            paper.backgroundColor = UIColor(Color.ground)
        }
    }

    /// More than a screen shows. The others go, the least recent first.
    private static let limit = 12

    private let space: Space
    private let list: UIHostingController<AnyView>
    private let content: (OpenThread, _ bar: CGFloat) -> AnyView
    /// The most recent is the last, and in front.
    private var pages: [Page] = []
    private weak var shown: Page?
    /// The page that `shown` slides over. Without one, that is the list.
    private weak var covered: Page?
    /// The height of the bar at the bottom over a page that opens.
    var bar = SpaceLayout.bar
    /// Without the list, a page opens over what is under the sheet.
    var showsList = true {
        didSet {
            list.view.isHidden = !showsList
            corners.backgroundColor = showsList ? UIColor(Color.ground) : .clear
            sheet.layer.shadowOpacity = showsList ? 0.18 : 0
        }
    }
    /// Has the shadow, and the corners cut what is inside.
    private let sheet = UIView()
    private let corners = UIView()
    private let shade = UIView()

    init(space: Space, list: AnyView, page: @escaping (OpenThread, _ bar: CGFloat) -> AnyView) {
        self.space = space
        self.list = UIHostingController(rootView: list)
        content = page
        super.init(nibName: nil, bundle: nil)
        space.pages = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = PassingView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        sheet.layer.shadowOpacity = 0.18
        sheet.layer.shadowRadius = 30
        corners.layer.cornerRadius = 40
        corners.layer.cornerCurve = .continuous
        corners.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        corners.clipsToBounds = true
        corners.backgroundColor = UIColor(Color.ground)
        shade.backgroundColor = .black
        shade.alpha = 0
        shade.isUserInteractionEnabled = false
        view.addSubview(sheet)
        sheet.addSubview(corners)
        add(list, to: corners)
        corners.addSubview(shade)
    }

    override func updateProperties() {
        super.updateProperties()
        sheet.accessibilityElementsHidden = space.rise < 0.5
        // Empty over a card, it would still take the touches.
        sheet.isUserInteractionEnabled = space.rise > 0.5 || showsList
        list.view.accessibilityElementsHidden = space.showsThread
        for page in pages { page.paper.accessibilityElementsHidden = !space.showsThread || page.thread !== space.thread }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard corners.bounds.size != view.bounds.size else { return }
        for part in [sheet, corners, list.view!, shade] { fill(part) }
        sheet.layer.shadowPath = UIBezierPath(roundedRect: sheet.bounds, cornerRadius: 40).cgPath
        // Far enough to take its shadow away with it.
        space.sheet.parts = [.init(view: sheet, path: "transform.translation.y", start: view.bounds.height + 60, end: 0)]
    }

    var front: OpenThread? { shown?.thread }
    var under: OpenThread? { covered?.thread }

    func isReady(_ id: String) -> Bool {
        pages.contains { $0.thread.id == id && $0.bar == bar }
    }

    /// Puts the page of a thread in front, over another page or over the list, for the slide to move it
    /// from `place`. It is empty until it is built.
    func show(_ thread: OpenThread, over under: OpenThread?, at place: CGFloat) {
        let page = page(of: thread), under = under.map { self.page(of: $0) }, width = view.bounds.width
        guard page !== shown || under !== covered else { return }
        for old in [shown, covered] where old !== page && old !== under {
            old?.paper.transform = CGAffineTransform(translationX: width, y: 0)
        }
        (shown, covered) = (page, under)
        pages.removeAll { $0 === page }
        pages.append(page)
        for part in [under?.paper, shade, page.paper] { if let part { corners.bringSubviewToFront(part) } }
        space.page.parts = []
        space.page.put(at: place)
        space.page.parts = [
            .init(view: page.paper, path: "transform.translation.x", start: width, end: 0),
            .init(view: under?.paper ?? list.view, path: "transform.translation.x", start: 0, end: -width * 0.28),
            .init(view: shade, path: "opacity", start: 0, end: 0.25),
        ]
    }

    /// Builds the page of a thread, when it can out of sight before the user opens it.
    func build(_ thread: OpenThread) {
        guard !isReady(thread.id) else { return }
        let page = page(of: thread)
        page.bar = bar
        if let host = page.host {
            host.rootView = content(thread, bar)
            return
        }
        let host = UIHostingController(rootView: content(thread, bar))
        page.host = host
        add(host, to: page.paper)
        host.view.frame = page.paper.bounds
    }

    /// Forgets the least recent page that is not in sight, when there are more than a screen needs.
    func makeRoom(onScreen: Set<String>) {
        guard pages.count >= Self.limit,
              let old = pages.first(where: { $0 !== shown && $0 !== covered && !onScreen.contains($0.thread.id) }) else { return }
        old.host?.willMove(toParent: nil)
        old.paper.removeFromSuperview()
        old.host?.removeFromParent()
        pages.removeAll { $0 === old }
    }

    private func page(of thread: OpenThread) -> Page {
        if let page = pages.first(where: { $0.thread === thread }) { return page }
        let page = Page(thread: thread)
        fill(page.paper)
        page.paper.transform = CGAffineTransform(translationX: view.bounds.width, y: 0)
        page.paper.accessibilityElementsHidden = true
        corners.addSubview(page.paper)
        pages.append(page)
        return page
    }

    private func fill(_ part: UIView) {
        part.bounds.size = view.bounds.size
        part.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    private func add(_ host: UIHostingController<AnyView>, to parent: UIView) {
        addChild(host)
        host.view.backgroundColor = .clear
        // The layout of the space counts them already, with the keyboard.
        host.safeAreaRegions = []
        parent.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

/// What is under it gets the touches that its views do not take.
private final class PassingView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === self ? nil : view
    }
}
