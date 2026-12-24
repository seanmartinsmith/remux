import UIKit
import XCTest
@testable import Remux

final class TerminalBackSwipeTests: XCTestCase {
    // MARK: Rules

    func testOnlyTheEdgeStartsASwipe() {
        XCTAssertTrue(TerminalBackSwipe.startsAtEdge(0))
        XCTAssertTrue(TerminalBackSwipe.startsAtEdge(23))
        XCTAssertFalse(TerminalBackSwipe.startsAtEdge(24))
        XCTAssertFalse(TerminalBackSwipe.startsAtEdge(200))
    }

    func testOnlyADragClearlyToTheRightBegins() {
        let begins = { (x: CGFloat, y: CGFloat) in TerminalBackSwipe.shouldBegin(travel: CGPoint(x: x, y: y)) }
        XCTAssertTrue(begins(12, 0))
        XCTAssertTrue(begins(12, -6))
        XCTAssertFalse(begins(0, 0))
        XCTAssertFalse(begins(0, 12), "a scroll")
        XCTAssertFalse(begins(8, 12), "a scroll that leans to the right")
        XCTAssertFalse(begins(20, 14), "neither one nor the other")
        XCTAssertFalse(begins(-12, 0), "out of the screen")
    }

    func testNoDragBeginsBothASwipeAndAScroll() {
        for degrees in stride(from: 0.0, to: 90, by: 0.5) {
            let travel = CGPoint(x: 100 * cos(degrees * .pi / 180), y: 100 * sin(degrees * .pi / 180))
            let scrolls = GhosttySurfacePanGesture.routeForwardingScrollShouldBegin(forVelocity: travel, translation: travel)
            XCTAssertFalse(scrolls && TerminalBackSwipe.shouldBegin(travel: travel), "\(degrees) degrees")
        }
    }

    func testLettingGoFarEnoughOrFastEnoughGoesBack() {
        let goes = { (x: CGFloat, y: CGFloat, speed: CGFloat) in
            TerminalBackSwipe.goes(travel: CGPoint(x: x, y: y), speed: speed)
        }
        XCTAssertTrue(goes(80, 0, 0))
        XCTAssertFalse(goes(79, 0, 0), "let go early")
        XCTAssertTrue(goes(30, 0, 1_000), "a flick")
        XCTAssertTrue(goes(90, 0, -400), "where the sign is filled, whichever way the finger was moving")
        XCTAssertFalse(goes(70, 0, -400))
        XCTAssertFalse(goes(90, 100, 0), "turned into a scroll")
    }

    // MARK: Following a finger

    @MainActor
    func testASwipeAsksShowsTheSignAndGoesBack() async {
        let program = Program()
        let (_, swipe) = interaction(program)
        drag(swipe, .began, 12)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked"])
        XCTAssertFalse(swipe.sign.isHidden)
        XCTAssertFalse(swipe.sign.isFilled)
        drag(swipe, .changed, 90)
        XCTAssertTrue(swipe.sign.isFilled)
        drag(swipe, .ended, 90)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked", "went"])
    }

    @MainActor
    func testLettingGoEarlyChangesNothing() async {
        let program = Program()
        let (_, swipe) = interaction(program)
        drag(swipe, .began, 12)
        await program.settle()
        drag(swipe, .changed, 90)
        drag(swipe, .changed, 40)
        XCTAssertFalse(swipe.sign.isFilled)
        drag(swipe, .ended, 40)
        drag(swipe, .began, 12)
        drag(swipe, .changed, 90)
        drag(swipe, .cancelled, 90)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked", "asked"])
    }

    @MainActor
    func testWhereThereIsNoWayBackNothingShowsOrGoes() async {
        let program = Program()
        program.isOffered = false
        let (_, swipe) = interaction(program)
        var windowSwipes = 0
        swipe.onNoWayBack = { windowSwipes += 1 }
        drag(swipe, .began, 12)
        await program.settle()
        drag(swipe, .changed, 90)
        XCTAssertTrue(swipe.sign.isHidden)
        drag(swipe, .ended, 90)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked"])
        XCTAssertTrue(swipe.sign.isHidden)
        XCTAssertEqual(windowSwipes, 1, "it is the swipe to the window before")

        drag(swipe, .began, 12)
        drag(swipe, .ended, 40)
        drag(swipe, .began, 45, speed: 700)
        drag(swipe, .ended, 45, speed: 700)
        await program.settle()
        XCTAssertEqual(windowSwipes, 2, "one let go early isn't, a flick is")
    }

    @MainActor
    func testAFlickOverBeforeTheAnswerGoesBack() async {
        let program = Program()
        let (_, swipe) = interaction(program)
        drag(swipe, .began, 45, speed: 700)
        drag(swipe, .ended, 45, speed: 700)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked", "went"])
    }

    @MainActor
    func testAFingerThatRestedIsNoFlick() async {
        let program = Program()
        let (_, swipe) = interaction(program)
        drag(swipe, .began, 30, speed: 1_500)
        drag(swipe, .changed, 45, speed: 1_500)
        try? await Task.sleep(for: .seconds(TerminalBackSwipe.restingTime * 2))
        drag(swipe, .ended, 45, speed: 1_500)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked"])
    }

    @MainActor
    func testASecondSwipeRightAfterGoesNowhere() async {
        let program = Program()
        let (_, swipe) = interaction(program)
        var windowSwipes = 0
        swipe.onNoWayBack = { windowSwipes += 1 }
        for _ in 0 ..< 2 {
            drag(swipe, .began, 12)
            await program.settle()
            drag(swipe, .ended, 90)
            await program.settle()
        }
        XCTAssertEqual(program.calls, ["asked", "went"])
        XCTAssertEqual(windowSwipes, 0)
        try? await Task.sleep(for: .seconds(TerminalBackSwipeInteraction.rest))
        drag(swipe, .began, 12)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked", "went", "asked"])
    }

    @MainActor
    func testABackendWithoutAWayBackLeavesTheEdgeAlone() {
        let (_, swipe) = interaction(nil)
        XCTAssertFalse(swipe.recognizer.isEnabled)
        swipe.programBack = Program().back
        XCTAssertTrue(swipe.recognizer.isEnabled)
        swipe.programBack = nil
        XCTAssertFalse(swipe.recognizer.isEnabled)
    }

    // MARK: Helpers

    @MainActor
    private final class Program {
        var isOffered = true
        private(set) var calls: [String] = []

        var back: TerminalProgramBack {
            TerminalProgramBack(
                isOffered: { @MainActor _ in
                    self.calls.append("asked")
                    return self.isOffered
                },
                go: { @MainActor _ in
                    self.calls.append("went")
                    return true
                }
            )
        }

        /// The interaction's tasks run on the main actor, which this gives up until they have.
        func settle() async {
            for _ in 0 ..< 20 { await Task.yield() }
        }
    }

    @MainActor
    private func interaction(_ program: Program?) -> (UIView, TerminalBackSwipeInteraction) {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 700))
        let surface = UUID()
        let swipe = TerminalBackSwipeInteraction(view: view) { _ in surface }
        swipe.programBack = program?.back
        return (view, swipe)
    }

    @MainActor
    private func drag(_ swipe: TerminalBackSwipeInteraction, _ state: UIGestureRecognizer.State, _ x: CGFloat, speed: CGFloat = 0) {
        if state == .began { swipe.touchDown(at: CGPoint(x: 5, y: 300)) }
        swipe.follow(state, to: CGPoint(x: 5 + x, y: 300), speed: speed)
    }
}
