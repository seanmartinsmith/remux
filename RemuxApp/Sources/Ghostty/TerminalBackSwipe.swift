import UIKit

/// The way back that a backend finds in the program a surface shows, to the screen it was opened from.
struct TerminalProgramBack {
    /// Whether the program can go back now. Asking changes nothing.
    let isOffered: (UUID) async -> Bool
    /// Takes it back. False when it was left as it is.
    let go: (UUID) async -> Bool
}

/// When a drag from the terminal's left edge is a swipe back. A drag's travel is from where the finger touched down:
/// UIKit's own translation starts where it recognized the pan, which for a quick flick is where the finger lifts.
enum TerminalBackSwipe {
    /// How far from the edge a swipe starts, the margin included. Everything further in is left to the terminal.
    static let edgeWidth: CGFloat = 24
    /// How far it has to go for letting go to take the program back.
    static let distance: CGFloat = 80
    /// How long a flick's speed counts for on top of its travel.
    private static let projectedTime: CGFloat = 0.15
    /// A finger that hasn't moved for this long rests, though UIKit still gives the speed it had.
    static let restingTime: TimeInterval = 0.1
    /// How much further to the right than up or down. Scroll views begin up to 60 degrees off their own axis, 1.73 times,
    /// so no drag is both.
    private static let slope: CGFloat = 1.75

    static func startsAtEdge(_ x: CGFloat) -> Bool { x < edgeWidth }

    static func shouldBegin(travel: CGPoint) -> Bool {
        travel.x > 0 && travel.x >= abs(travel.y) * slope
    }

    /// Whether letting go here takes the program back: `speed` is to the right, for a flick.
    static func goes(travel: CGPoint, speed: CGFloat = 0) -> Bool {
        abs(travel.y) < travel.x && travel.x + max(speed, 0) * projectedTime >= distance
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

    /// The swipe between windows, which waits at the edge until a drag isn't this one.
    weak var windowSwipe: UIGestureRecognizer?
    /// Called for a swipe that would have gone back where there is no way back.
    var onNoWayBack: (() -> Void)?

    /// The program takes a moment to show where it went, and a second swipe in that time was meant for where it was.
    static let rest: TimeInterval = 0.5

    let sign = TerminalBackSwipeSign()
    let recognizer = UIPanGestureRecognizer()
    private weak var view: UIView?
    private let surfaceID: (CGPoint) -> UUID?

    private struct Swipe {
        let surfaceID: UUID
        let answer: Task<Bool, Never>
        /// Nil until the backend has answered.
        var isOffered: Bool?
        var travel = CGPoint.zero
        var speed: CGFloat = 0
        var movedAt: TimeInterval = 0
        var y: CGFloat = 0
    }

    private var touchedDownAt = CGPoint.zero
    private var swipe: Swipe?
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
        follow(recognizer.state, to: recognizer.location(in: view), speed: recognizer.velocity(in: view).x)
    }

    func touchDown(at point: CGPoint) {
        touchedDownAt = point
    }

    func follow(_ state: UIGestureRecognizer.State, to point: CGPoint, speed: CGFloat) {
        if state == .began { begin() }
        let now = CACurrentMediaTime()
        let isResting = state == .ended && now - (swipe?.movedAt ?? now) > TerminalBackSwipe.restingTime
        swipe?.travel = travel(to: point)
        swipe?.speed = isResting ? 0 : speed
        swipe?.movedAt = now
        swipe?.y = point.y
        switch state {
        case .began, .changed: showSign()
        case .ended: end()
        default:
            swipe = nil
            sign.leave()
        }
    }

    private func travel(to point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - touchedDownAt.x, y: point.y - touchedDownAt.y)
    }

    /// A swipe while the last one is still going back does nothing.
    private func begin() {
        guard let programBack, !isGoing, CACurrentMediaTime() >= restsUntil,
              let surfaceID = surfaceID(touchedDownAt)
        else { return }
        let answer = Task { await programBack.isOffered(surfaceID) }
        swipe = Swipe(surfaceID: surfaceID, answer: answer)
        Task {
            let isOffered = await answer.value
            guard swipe?.answer == answer else { return }
            swipe?.isOffered = isOffered
            showSign()
        }
    }

    /// There is no sign where there is no way back.
    private func showSign() {
        guard let swipe, swipe.isOffered == true else { return }
        sign.show(
            progress: swipe.travel.x / TerminalBackSwipe.distance,
            goes: TerminalBackSwipe.goes(travel: swipe.travel),
            y: swipe.y
        )
    }

    /// A flick can be over before the backend has answered, so it waits for that here.
    private func end() {
        guard let swipe, let programBack, TerminalBackSwipe.goes(travel: swipe.travel, speed: swipe.speed) else {
            swipe = nil
            return sign.leave()
        }
        self.swipe = nil
        isGoing = true
        Task {
            let isOffered = await swipe.answer.value
            let went = isOffered ? await programBack.go(swipe.surfaceID) : false
            isGoing = false
            if went {
                restsUntil = CACurrentMediaTime() + Self.rest
                Haptic.tap()
                sign.confirm(y: swipe.y)
            } else {
                sign.leave()
                if !isOffered { onNoWayBack?() }
            }
        }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: view)
        guard TerminalBackSwipe.startsAtEdge(point.x), !(touch.view is GhosttySelectionHandleView) else { return false }
        if recognizer.numberOfTouches == 0 { touchDown(at: point) }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        TerminalBackSwipe.shouldBegin(travel: travel(to: recognizer.location(in: view)))
    }

    /// Scrolling doesn't wait: it begins on no drag that this does, and a thumb resting on the edge would hold it up.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        otherGestureRecognizer === windowSwipe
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
        if isHidden {
            isHidden = false
            fill(goes)
        } else if goes != isFilled {
            UIView.animate(withDuration: 0.12) { self.fill(goes) }
        }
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
