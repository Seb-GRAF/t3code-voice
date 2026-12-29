import SwiftUI
import UIKit

/// The sheet of the threads: the list, and the pages of the threads over it. Each is built and
/// updated apart from the rest of the screen, and Core Animation moves them.
struct Sheet: UIViewControllerRepresentable {
    let space: Space
    let list: AnyView
    let page: (OpenThread, _ bar: CGFloat) -> AnyView

    func makeUIViewController(context: Context) -> SheetController {
        SheetController(space: space, list: list, page: page)
    }

    func updateUIViewController(_ sheet: SheetController, context: Context) {
        withTransaction(context.transaction) { sheet.update(list: list, page: page) }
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
    private var page: (OpenThread, _ bar: CGFloat) -> AnyView
    /// The most recent is the last, and in front.
    private var pages: [Page] = []
    private weak var shown: Page?
    /// The height of the bar at the bottom over a page that opens.
    var bar = SpaceLayout.bar
    /// Has the shadow, and the corners cut what is inside.
    private let sheet = UIView()
    private let corners = UIView()
    private let shade = UIView()

    init(space: Space, list: AnyView, page: @escaping (OpenThread, _ bar: CGFloat) -> AnyView) {
        self.space = space
        self.list = UIHostingController(rootView: list)
        self.page = page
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

    func update(list: AnyView, page: @escaping (OpenThread, _ bar: CGFloat) -> AnyView) {
        self.list.rootView = list
        self.page = page
        // The others get it when they show.
        if let shown { shown.host?.rootView = page(shown.thread, shown.bar) }
    }

    func isReady(_ id: String) -> Bool {
        pages.contains { $0.thread.id == id && $0.bar == bar }
    }

    /// Puts the page of a thread in front, for the slide to bring it in. It is empty until it is built.
    func show(_ thread: OpenThread) {
        let page = pages.first { $0.thread === thread } ?? add(thread)
        guard page !== shown else { return }
        shown?.paper.transform = CGAffineTransform(translationX: view.bounds.width, y: 0)
        shown = page
        pages.removeAll { $0 === page }
        pages.append(page)
        corners.bringSubviewToFront(page.paper)
        page.host?.rootView = self.page(thread, page.bar)
        let width = view.bounds.width
        space.page.parts = [
            .init(view: page.paper, path: "transform.translation.x", start: width, end: 0),
            .init(view: list.view, path: "transform.translation.x", start: 0, end: -width * 0.28),
            .init(view: shade, path: "opacity", start: 0, end: 0.25),
        ]
    }

    /// Builds the page of a thread, when it can out of sight before the user opens it.
    func build(_ thread: OpenThread) {
        guard !isReady(thread.id) else { return }
        let page = pages.first { $0.thread === thread } ?? add(thread)
        page.bar = bar
        if let host = page.host {
            host.rootView = self.page(thread, bar)
            return
        }
        let host = UIHostingController(rootView: self.page(thread, bar))
        page.host = host
        add(host, to: page.paper)
        host.view.frame = page.paper.bounds
    }

    /// Forgets the least recent page that is not in sight, when there are more than a screen needs.
    func makeRoom(onScreen: Set<String>) {
        guard pages.count >= Self.limit,
              let old = pages.first(where: { $0 !== shown && !onScreen.contains($0.thread.id) }) else { return }
        old.host?.willMove(toParent: nil)
        old.paper.removeFromSuperview()
        old.host?.removeFromParent()
        pages.removeAll { $0 === old }
    }

    private func add(_ thread: OpenThread) -> Page {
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
