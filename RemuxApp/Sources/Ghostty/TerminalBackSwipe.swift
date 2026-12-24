import UIKit

/// The way back that a backend finds in the program a surface shows, to the screen it was opened from.
struct TerminalProgramBack {
    /// Whether the program can go back now. Asking changes nothing.
    let isOffered: (UUID) async -> Bool
    /// Takes it back. False when it was left as it is.
    let go: (UUID) async -> Bool
}

/// When a drag from the terminal's left edge is a swipe back.
enum TerminalBackSwipe {
    /// How far from the edge a swipe starts, the margin included. Everything further in is left to the terminal.
    static let edgeWidth: CGFloat = 24
    /// How far it has to go for letting go to take the program back.
    static let distance: CGFloat = 80
    /// How long the finger's speed counts for on top of the way it went, so a flick goes back and a finger already
    /// returning to the edge doesn't.
    private static let projectedTime: CGFloat = 0.15

    static func startsAtEdge(_ x: CGFloat) -> Bool { x < edgeWidth }

    /// A drag that isn't clearly to the right is a scroll or a window swipe, which wait for this answer.
    static func shouldBegin(translation: CGPoint, velocity: CGPoint) -> Bool {
        guard let axis = GhosttySurfacePanGesture.axis(forTranslation: translation) else {
            return velocity.x > 0 && GhosttySurfacePanGesture.horizontalNavigationShouldBegin(forVelocity: velocity)
        }
        return axis == .horizontal && translation.x > 0
    }

    /// Whether letting go here takes the program back.
    static func goes(translation: CGPoint, velocity: CGPoint) -> Bool {
        abs(translation.y) < translation.x && translation.x + velocity.x * projectedTime >= distance
    }
}

/// Follows a swipe back over `view`: asks whether there is a way back as it begins, shows a sign while there is, and goes
/// back when the finger lets go far enough in.
@MainActor
final class TerminalBackSwipeInteraction: NSObject, UIGestureRecognizerDelegate {
    var programBack: TerminalProgramBack? {
        didSet {
            guard (programBack != nil) != recognizer.isEnabled else { return }
            recognizer.isEnabled = programBack != nil
        }
    }

    /// The program takes a moment to show where it went, and a second swipe in that time was meant for where it was.
    static let rest: TimeInterval = 0.5

    let sign = TerminalBackSwipeSign()
    let recognizer = UIPanGestureRecognizer()
    private weak var view: UIView?
    private let surfaceID: (CGPoint) -> UUID?

    private struct Swipe {
        let surfaceID: UUID
        let number: Int
        /// Nil until the backend has answered.
        var isOffered: Bool?
        var translation = CGPoint.zero
        var velocity = CGPoint.zero
        var y: CGFloat
    }

    private var swipe: Swipe?
    private var swipeCount = 0
    private var isGoing = false
    private var restsUntil: TimeInterval = 0

    /// `surfaceID` is the surface a touch at a point of `view` reaches.
    init(view: UIView, surfaceID: @escaping (CGPoint) -> UUID?) {
        self.view = view
        self.surfaceID = surfaceID
        super.init()
        recognizer.maximumNumberOfTouches = 1
        recognizer.isEnabled = false
        recognizer.delegate = self
        recognizer.addTarget(self, action: #selector(handlePan(_:)))
        view.addGestureRecognizer(recognizer)
        view.addSubview(sign)
    }

    // MARK: Following the finger

    @objc
    private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        follow(
            recognizer.state,
            at: recognizer.location(in: view),
            translation: recognizer.translation(in: view),
            velocity: recognizer.velocity(in: view)
        )
    }

    func follow(_ state: UIGestureRecognizer.State, at point: CGPoint, translation: CGPoint, velocity: CGPoint) {
        if state == .began { begin(at: point) }
        swipe?.translation = translation
        swipe?.velocity = velocity
        swipe?.y = point.y
        switch state {
        case .began, .changed: showSign()
        case .ended: end()
        default:
            swipe = nil
            sign.leave()
        }
    }

    private func begin(at point: CGPoint) {
        guard let programBack, canBegin, let surfaceID = surfaceID(point) else { return }
        swipeCount += 1
        let number = swipeCount
        swipe = Swipe(surfaceID: surfaceID, number: number, y: point.y)
        Task {
            let isOffered = await programBack.isOffered(surfaceID)
            guard swipe?.number == number else { return }
            swipe?.isOffered = isOffered
            showSign()
        }
    }

    /// There is no sign where there is no way back.
    private func showSign() {
        guard let swipe, swipe.isOffered == true else { return }
        sign.show(
            progress: swipe.translation.x / TerminalBackSwipe.distance,
            goes: TerminalBackSwipe.goes(translation: swipe.translation, velocity: swipe.velocity),
            y: swipe.y
        )
    }

    /// A flick can be over before the backend has answered. It goes back all the same, since the backend decides again
    /// as it does.
    private func end() {
        guard let swipe, let programBack else { return sign.leave() }
        self.swipe = nil
        guard swipe.isOffered != false,
              TerminalBackSwipe.goes(translation: swipe.translation, velocity: swipe.velocity)
        else { return sign.leave() }
        isGoing = true
        Task {
            let went = await programBack.go(swipe.surfaceID)
            isGoing = false
            guard went else { return sign.leave() }
            restsUntil = CACurrentMediaTime() + Self.rest
            Haptic.tap()
            sign.confirm(y: swipe.y)
        }
    }

    private var canBegin: Bool { !isGoing && CACurrentMediaTime() >= restsUntil }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        TerminalBackSwipe.startsAtEdge(touch.location(in: view).x) && !(touch.view is GhosttySelectionHandleView)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        canBegin && TerminalBackSwipe.shouldBegin(
            translation: recognizer.translation(in: view),
            velocity: recognizer.velocity(in: view)
        )
    }

    /// Scrolling and the window swipe wait at the edge until this isn't a swipe back, which is known as soon as they
    /// would begin. A touch further in never gets here.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer
    }
}

/// The arrow that comes in from the edge beside the finger, and fills once letting go goes back.
final class TerminalBackSwipeSign: UIView {
    private static let size: CGFloat = 40
    private static let inset: CGFloat = 8

    private let arrow = UIImageView(image: UIImage(
        systemName: "chevron.left",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
    ))
    private(set) var isFilled = false
    private var isLeaving = false

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isUserInteractionEnabled = false
        isHidden = true
        layer.cornerRadius = Self.size / 2
        arrow.contentMode = .center
        arrow.frame = bounds
        addSubview(arrow)
        fill(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `progress` is 1 where it is fully in.
    func show(progress: CGFloat, goes: Bool, y: CGFloat) {
        if isLeaving {
            layer.removeAllAnimations()
            isLeaving = false
        }
        place(progress: progress, y: y)
        alpha = 1
        transform = .identity
        isHidden = false
        guard goes != isFilled else { return }
        UIView.animate(withDuration: 0.12) { self.fill(goes) }
    }

    /// Letting go here changes nothing.
    func leave() {
        guard !isHidden, !isLeaving else { return }
        animateAway { self.center.x = -Self.size / 2 }
    }

    /// The program went back, also after a flick too quick for the sign to have come in.
    func confirm(y: CGFloat) {
        show(progress: 1, goes: true, y: y)
        animateAway {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 1.3, y: 1.3)
        }
    }

    private func animateAway(_ changes: @escaping () -> Void) {
        isLeaving = true
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut, animations: changes) { finished in
            // Not finished, another swipe has brought it back.
            guard finished else { return }
            self.isHidden = true
            self.isLeaving = false
        }
    }

    private func place(progress: CGFloat, y: CGFloat) {
        let hidden = -Self.size / 2
        let shown = Self.inset + Self.size / 2
        let height = superview?.bounds.height ?? 0
        center = CGPoint(
            x: hidden + (shown - hidden) * min(max(progress, 0), 1),
            y: min(max(y, shown), max(height - shown, shown))
        )
    }

    private func fill(_ isFilled: Bool) {
        self.isFilled = isFilled
        backgroundColor = isFilled ? RemuxAccent.uiFill : .secondarySystemBackground
        arrow.tintColor = isFilled ? RemuxAccent.uiOnFill : .secondaryLabel
    }
}
