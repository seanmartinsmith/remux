import UIKit

/// How iOS moves two pages on the way back, measured picture by picture in Settings on iOS 27.1 (December 2026).
enum TerminalBackMotion {
    /// The page trails the finger by the way it went before its drag was one.
    static let slack: CGFloat = 12
    /// How far over the page has to be, as a part of the width, for letting go to finish the way.
    static let turningPoint: CGFloat = 0.39
    /// How far to the left the page beneath starts, as a part of the width.
    private static let shift: CGFloat = 0.3
    /// How much of its light the page beneath starts without.
    private static let shade: CGFloat = 0.1
    /// The spring both pages come to rest on.
    private static let damping: CGFloat = 0.85
    private static let response: CGFloat = 0.3

    static func page(travel: CGFloat) -> CGFloat { max(travel - slack, 0) }

    /// Where the page beneath is, and how dark, while the one over it is at `page`.
    static func beneath(page: CGFloat, width: CGFloat) -> (x: CGFloat, shade: CGFloat) {
        let left = 1 - page / max(width, 1)
        return (-left * shift * width, left * shade)
    }

    /// `speed` is toward where the page goes, which is `distance` away.
    @MainActor
    static func spring(speed: CGFloat, distance: CGFloat) -> UISpringTimingParameters {
        let frequency = 2 * CGFloat.pi / response
        return UISpringTimingParameters(
            mass: 1,
            stiffness: frequency * frequency,
            damping: 2 * damping * frequency,
            initialVelocity: CGVector(dx: speed / max(distance, 1), dy: 0)
        )
    }
}

/// The two pages of a swipe back, over the terminal: the one that goes, as it was when the finger took it, and the one it
/// came from, as it was last seen, or empty. It covers the terminal until that shows the second by itself.
@MainActor
final class TerminalBackTransition: UIView {
    private static let revealTime: TimeInterval = 0.12

    private let beneath = UIView()
    private let shade = UIView()
    private let page = UIView()
    private(set) var pageX: CGFloat = 0
    private var animator: UIViewPropertyAnimator?

    init(frame: CGRect, page shown: UIView, colors: (background: UIColor, edge: UIColor)) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = colors.background
        beneath.frame = bounds
        beneath.backgroundColor = colors.background
        shade.frame = bounds
        shade.backgroundColor = .black
        // The spring takes the page a little past where it comes to rest, and nothing may show behind its right edge.
        page.frame = CGRect(x: 0, y: 0, width: bounds.width * 1.1, height: bounds.height)
        page.backgroundColor = colors.background
        page.addSubview(shown)
        page.layer.shadowOpacity = 0.12
        page.layer.shadowRadius = 5
        page.layer.shadowOffset = .zero
        page.layer.shadowPath = UIBezierPath(rect: page.bounds).cgPath
        // Two dark pages have no edge between them.
        let edge = UIView(frame: CGRect(x: 0, y: 0, width: 1 / max(traitCollection.displayScale, 1), height: bounds.height))
        edge.backgroundColor = colors.edge
        page.addSubview(edge)
        for view in [beneath, shade, page] { addSubview(view) }
        place(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Where the picture of the page beneath is, when there is one.
    var pictureBeneath: CGRect? { beneath.subviews.first?.frame }

    /// From the top of `frame` on, at its full width: with the keyboard up the terminal has fewer rows than the picture, or
    /// the other way round.
    func showBeneath(_ image: CGImage, at frame: CGRect) {
        let height = frame.width * CGFloat(image.height) / CGFloat(image.width)
        let picture = UIView(frame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height))
        picture.layer.contents = image
        picture.layer.contentsGravity = .resize
        beneath.addSubview(picture)
    }

    /// With the finger. One far ahead, because the backend took its time to answer, is caught up with.
    func move(to x: CGFloat) {
        let isBehind = x - pageX > 30
        pageX = x
        animator?.stopAnimation(true)
        animator = nil
        guard isBehind else { return place(x) }
        let animator = UIViewPropertyAnimator(duration: 0.1, curve: .easeOut) { self.place(x) }
        animator.startAnimation()
        self.animator = animator
    }

    /// Slides the page out. `speed` is the finger's, to the right.
    func finish(speed: CGFloat) async {
        await slide(to: bounds.width, speed: speed)
    }

    /// Slides the page back over the other.
    func putBack(speed: CGFloat) async {
        await slide(to: 0, speed: -speed)
    }

    /// Gives way to the terminal, which shows the same.
    func reveal() async {
        await withCheckedContinuation { done in
            UIView.animate(withDuration: Self.revealTime) { self.alpha = 0 } completion: { _ in done.resume() }
        }
    }

    func remove() {
        animator?.stopAnimation(true)
        animator = nil
        removeFromSuperview()
    }

    private func slide(to x: CGFloat, speed: CGFloat) async {
        let spring = TerminalBackMotion.spring(speed: speed, distance: abs(x - pageX))
        animator?.stopAnimation(true)
        pageX = x
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: spring)
        animator.addAnimations { self.place(x) }
        animator.startAnimation()
        self.animator = animator
        // The spring's last tenth of a point takes as long as all of its way, and nothing is to wait for it.
        try? await Task.sleep(for: .seconds(0.3))
    }

    private func place(_ x: CGFloat) {
        let (left, dark) = TerminalBackMotion.beneath(page: x, width: bounds.width)
        page.transform = CGAffineTransform(translationX: x, y: 0)
        beneath.transform = CGAffineTransform(translationX: left, y: 0)
        shade.alpha = dark
    }
}
