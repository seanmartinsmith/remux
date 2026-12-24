import UIKit

/// The way back that a backend finds in the program a surface shows, to the screen it was opened from.
struct TerminalProgramBack {
    /// The session the program runs in, under which a picture of that screen is kept.
    let key: UUID
    /// Whether the program can go back now. Asking changes nothing.
    let isOffered: (UUID) async -> Bool
    /// Takes it back. False when it was left as it is.
    let go: (UUID) async -> Bool
    /// Whether it shows the screen that going back leads to. Asking changes nothing.
    let isThere: (UUID) async -> Bool
}

/// When a drag from the terminal's left edge is a swipe back. A drag's travel is from where the finger touched down:
/// UIKit's own translation starts where it recognized the pan, which for a quick flick is where the finger lifts.
enum TerminalBackSwipe {
    /// How far from the edge a swipe starts, the margin included. Everything further in is left to the terminal.
    static let edgeWidth: CGFloat = 24
    /// How long a flick's speed counts for on top of its travel.
    private static let projectedTime: CGFloat = 0.15
    /// A finger that hasn't moved for this long rests, though UIKit still gives the speed it had.
    static let restingTime: TimeInterval = 0.1
    /// A drag over sooner than this is a flick, and may have too few movements for UIKit to tell its speed.
    private static let flickTime: TimeInterval = 0.15
    /// How far a swipe between windows has to go.
    private static let windowDistance: CGFloat = 80
    /// How much further to the right than up or down. Scroll views begin up to 60 degrees off their own axis, 1.73 times,
    /// so no drag is both.
    private static let slope: CGFloat = 1.75

    static func startsAtEdge(_ x: CGFloat) -> Bool { x < edgeWidth }

    static func shouldBegin(travel: CGPoint) -> Bool {
        travel.x > 0 && travel.x >= abs(travel.y) * slope
    }

    /// Whether letting go with the page this far over takes the program back: `speed` is to the right, for a flick.
    static func goes(page: CGFloat, speed: CGFloat, width: CGFloat) -> Bool {
        page + speed * projectedTime >= width * TerminalBackMotion.turningPoint
    }

    /// The speed a finger lets go with, `time` after it came down: over a whole flick when that is more than UIKit says.
    static func speed(_ speed: CGFloat, travel: CGFloat, time: TimeInterval) -> CGFloat {
        guard speed >= 0, time > 0, time < flickTime else { return speed }
        return max(speed, travel / time)
    }

    static func switchesWindow(travel: CGPoint, speed: CGFloat) -> Bool {
        abs(travel.y) < travel.x && travel.x + max(speed, 0) * projectedTime >= windowDistance
    }
}

/// Follows a swipe back over `view`: asks whether there is a way back as a finger comes down at the edge, moves the page
/// with it while there is, and goes back when it lets go far enough over or flicks.
@MainActor
final class TerminalBackSwipeInteraction: NSObject, UIGestureRecognizerDelegate {
    /// What the swipe moves, from the view it runs over.
    struct Scene {
        /// A copy of all that is on screen now; nil when there is none to be had, and the program goes back without a page.
        let page: () -> UIView?
        /// The surface a touch at a point reaches.
        let surfaceID: (CGPoint) -> UUID?
        /// Where a surface has its picture, in the view, and the layer that shows it.
        let picture: (UUID) -> (layer: CALayer, frame: CGRect)?
        /// The page's own color, and that of the line at its edge.
        let colors: () -> (background: UIColor, edge: UIColor)
    }

    var programBack: TerminalProgramBack? {
        didSet {
            if programBack?.key != oldValue?.key {
                mayBeThere = true
                if let key = programBack?.key { pictures.load(key) }
            }
            guard (programBack != nil) != recognizer.isEnabled else { return }
            recognizer.isEnabled = programBack != nil
        }
    }

    /// The swipe between windows, which waits at the edge until a drag isn't this one.
    weak var windowSwipe: UIGestureRecognizer?
    /// Called for a swipe that would have gone back where there is no way back.
    var onNoWayBack: (() -> Void)?

    /// How long the program may take to show where it went before its own picture is shown whatever it is.
    static let arrivalTime: TimeInterval = 1.5
    /// How long the page may cover the terminal after the finger is up. On a link that has stalled the backend's answers
    /// come late or never.
    static let patience: TimeInterval = 2
    /// How long what the backend has already told takes to be drawn, at most.
    private static let drawingTime: TimeInterval = 0.08

    let recognizer = UIPanGestureRecognizer()
    private(set) var transition: TerminalBackTransition?
    private weak var view: UIView?
    private let scene: Scene
    private let pictures: TerminalBackPictures

    private struct Swipe {
        let id = UUID()
        let surfaceID: UUID
        let answer: Task<Bool, Never>
        var travel = CGPoint.zero
        var speed: CGFloat = 0
        var movedAt: TimeInterval = 0
    }

    private var touchedDownAt = CGPoint.zero
    private var touchedDownTime: TimeInterval = 0
    private var asked: (surfaceID: UUID, answer: Task<Bool, Never>)?
    private var swipe: Swipe?
    private var isGoing = false
    /// Whether the program may show the screen that going back leads to, so that a picture of it is worth taking.
    private var mayBeThere = true
    /// Whether a copy of the screen waits for the backend to say what it shows: one at a time, as each takes megabytes.
    private var isKeepingPicture = false
    private var leaving: NSObjectProtocol?

    init(view: UIView, pictures: TerminalBackPictures = .shared, scene: Scene) {
        self.view = view
        self.scene = scene
        self.pictures = pictures
        super.init()
        recognizer.maximumNumberOfTouches = 1
        recognizer.isEnabled = false
        recognizer.delegate = self
        recognizer.addTarget(self, action: #selector(handlePan(_:)))
        view.addGestureRecognizer(recognizer)
        leaving = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepPictureBeforeLeaving() }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            if let leaving { NotificationCenter.default.removeObserver(leaving) }
        }
    }

    private var width: CGFloat { view?.bounds.width ?? 0 }

    // MARK: Following the finger

    @objc
    private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        follow(recognizer.state, to: recognizer.location(in: view), speed: recognizer.velocity(in: view).x)
    }

    /// A finger came down, which may take the program to another screen. At the edge it may be a swipe, and the answer to
    /// whether there is a way back is under way before it moves.
    func touchDown(at point: CGPoint) {
        asked = nil
        guard !isGoing, let programBack, let surfaceID = scene.surfaceID(point) else { return }
        keepPicture(of: surfaceID)
        guard TerminalBackSwipe.startsAtEdge(point.x) else { return }
        touchedDownAt = point
        touchedDownTime = CACurrentMediaTime()
        asked = (surfaceID, Task { await programBack.isOffered(surfaceID) })
    }

    func follow(_ state: UIGestureRecognizer.State, to point: CGPoint, speed: CGFloat) {
        if state == .began { begin() }
        guard swipe != nil else { return }
        let now = CACurrentMediaTime()
        let isResting = state == .ended && now - (swipe?.movedAt ?? now) > TerminalBackSwipe.restingTime
        swipe?.travel = CGPoint(x: point.x - touchedDownAt.x, y: point.y - touchedDownAt.y)
        swipe?.speed = isResting ? 0 : TerminalBackSwipe.speed(
            speed, travel: point.x - touchedDownAt.x, time: now - touchedDownTime
        )
        swipe?.movedAt = now
        switch state {
        case .began, .changed: movePage()
        case .ended: end()
        default: letGo()
        }
    }

    /// A swipe while the last one is still going back does nothing.
    private func begin() {
        guard !isGoing, let asked else { return }
        self.asked = nil
        // One that is still coming to rest gives way.
        transition?.remove()
        transition = nil
        let swipe = Swipe(surfaceID: asked.surfaceID, answer: asked.answer)
        self.swipe = swipe
        Task {
            guard await swipe.answer.value, self.swipe?.id == swipe.id else { return }
            transition = makeTransition(for: swipe.surfaceID)
            movePage()
        }
    }

    /// There is no page to move where there is no way back.
    private func movePage() {
        guard let swipe, let transition else { return }
        transition.move(to: TerminalBackMotion.page(travel: swipe.travel.x))
    }

    private func letGo() {
        guard let swipe else { return }
        self.swipe = nil
        guard let transition else { return }
        Task {
            await transition.putBack(speed: swipe.speed)
            transition.remove()
            if self.transition === transition { self.transition = nil }
        }
    }

    /// A flick can be over before the backend has answered, so it waits for that here.
    private func end() {
        guard let swipe, let programBack else { return }
        let page = TerminalBackMotion.page(travel: swipe.travel.x)
        let goes = TerminalBackSwipe.goes(page: page, speed: swipe.speed, width: width)
        GhosttyRuntimeTrace.perf(
            "backswipe.end page=\(Int(page)) speed=\(Int(swipe.speed)) width=\(Int(width)) goes=\(goes) "
                + "after=\(Int((CACurrentMediaTime() - touchedDownTime) * 1_000))ms"
        )
        guard goes || (transition == nil && TerminalBackSwipe.switchesWindow(travel: swipe.travel, speed: swipe.speed))
        else { return letGo() }
        self.swipe = nil
        isGoing = true
        let deadline = CACurrentMediaTime() + Self.patience
        let limit = Task {
            try await Task.sleep(for: .seconds(Self.patience))
            letGoOfPage()
        }
        Task {
            defer {
                limit.cancel()
                isGoing = false
            }
            let isOffered = await swipe.answer.value
            // Too late, he is doing something else by now.
            guard CACurrentMediaTime() < deadline else { return letGoOfPage() }
            guard isOffered else {
                if TerminalBackSwipe.switchesWindow(travel: swipe.travel, speed: swipe.speed) { onNoWayBack?() }
                return
            }
            guard goes else { return letGoOfPage() }
            let transition = transition ?? makeTransition(for: swipe.surfaceID)
            self.transition = transition
            transition?.move(to: page)
            async let slidOut: Void? = transition?.finish(speed: swipe.speed)
            if await programBack.go(swipe.surfaceID) {
                await arrival(of: programBack, in: swipe.surfaceID)
                await slidOut
                mayBeThere = true
                keepPicture(of: swipe.surfaceID)
                await transition?.reveal()
            } else {
                await transition?.putBack(speed: 0)
            }
            letGoOfPage()
        }
    }

    private func letGoOfPage() {
        transition?.remove()
        transition = nil
    }

    /// Until the terminal shows the screen the program went back to.
    private func arrival(of programBack: TerminalProgramBack, in surfaceID: UUID) async {
        let deadline = CACurrentMediaTime() + Self.arrivalTime
        while CACurrentMediaTime() < deadline, !(await programBack.isThere(surfaceID)) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        try? await Task.sleep(for: .seconds(Self.drawingTime))
    }

    private func makeTransition(for surfaceID: UUID) -> TerminalBackTransition? {
        guard let view, let page = scene.page() else { return nil }
        let transition = TerminalBackTransition(frame: view.bounds, page: page, colors: scene.colors())
        if let programBack, let (layer, frame) = scene.picture(surfaceID), let image = pictures.picture(programBack.key),
           GhosttyIOSurfaceFrame.dimensions(in: layer)?.width == image.width {
            transition.showBeneath(image, at: frame)
        }
        view.addSubview(transition)
        return transition
    }

    // MARK: The page beneath

    /// Keeps what the surface shows now if that is the screen going back leads to. It is copied first: the answer comes
    /// from before the touch, or the leave, has changed anything.
    private func keepPicture(of surfaceID: UUID) {
        guard mayBeThere, !isKeepingPicture, let programBack, let (layer, _) = scene.picture(surfaceID),
              let frame = try? GhosttyIOSurfaceFrame.read(from: layer)
        else { return }
        isKeepingPicture = true
        Task {
            defer { isKeepingPicture = false }
            let isThere = await programBack.isThere(surfaceID)
            guard self.programBack?.key == programBack.key else { return }
            mayBeThere = isThere
            if isThere { pictures.keep(frame, programBack.key) }
        }
    }

    private func keepPictureBeforeLeaving() {
        guard !isGoing, let view, view.window != nil,
              let surfaceID = scene.surfaceID(CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        else { return }
        keepPicture(of: surfaceID)
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: view)
        if recognizer.numberOfTouches == 0 { touchDown(at: point) }
        return TerminalBackSwipe.startsAtEdge(point.x) && !(touch.view is GhosttySelectionHandleView)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = recognizer.location(in: view)
        return TerminalBackSwipe.shouldBegin(
            travel: CGPoint(x: point.x - touchedDownAt.x, y: point.y - touchedDownAt.y)
        )
    }

    /// Scrolling doesn't wait: it begins on no drag that this does, and a thumb resting on the edge would hold it up.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        otherGestureRecognizer === windowSwipe
    }
}
