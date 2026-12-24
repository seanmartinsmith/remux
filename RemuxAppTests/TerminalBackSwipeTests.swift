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
        let goes = { (page: CGFloat, speed: CGFloat) in TerminalBackSwipe.goes(page: page, speed: speed, width: 400) }
        XCTAssertTrue(goes(160, 0))
        XCTAssertFalse(goes(150, 0), "let go early")
        XCTAssertTrue(goes(45, 1_000), "a flick")
        XCTAssertFalse(goes(80, 450), "a slow one")
        XCTAssertFalse(goes(200, -900), "thrown back")
    }

    func testAFlickHasTheSpeedOfAllItsWay() {
        XCTAssertEqual(TerminalBackSwipe.speed(0, travel: 45, time: 0.05), 900, accuracy: 0.1, "too few movements to tell")
        XCTAssertEqual(TerminalBackSwipe.speed(1_200, travel: 45, time: 0.05), 1_200)
        XCTAssertEqual(TerminalBackSwipe.speed(100, travel: 90, time: 0.4), 100, "a drag that slowed down")
        XCTAssertEqual(TerminalBackSwipe.speed(-300, travel: 45, time: 0.05), -300, "thrown back")
    }

    func testThePageBeneathComesInAtItsOwnPace() {
        let start = TerminalBackMotion.beneath(page: 0, width: 400), end = TerminalBackMotion.beneath(page: 400, width: 400)
        XCTAssertEqual(start.x, -120, accuracy: 0.01)
        XCTAssertEqual(start.shade, 0.1, accuracy: 0.001)
        XCTAssertEqual(end.x, 0, accuracy: 0.01)
        XCTAssertEqual(end.shade, 0, accuracy: 0.001)
        XCTAssertEqual(TerminalBackMotion.page(travel: 112), 100)
        XCTAssertEqual(TerminalBackMotion.page(travel: 5), 0)
    }

    // MARK: Following a finger

    @MainActor
    func testThePageFollowsTheFingerAndGoes() async {
        let program = Program()
        let (view, swipe) = interaction(program)
        drag(swipe, .began, 12)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked"])
        drag(swipe, .changed, 32)
        XCTAssertEqual(swipe.transition?.pageX, 20)
        XCTAssertTrue(swipe.transition?.superview === view)
        drag(swipe, .changed, 200)
        drag(swipe, .ended, 200)
        await until { swipe.transition == nil }
        XCTAssertEqual(program.calls, ["asked", "went"])
        XCTAssertFalse(view.subviews.contains { $0 is TerminalBackTransition })
    }

    @MainActor
    func testLettingGoEarlyChangesNothing() async {
        let program = Program()
        let (view, swipe) = interaction(program)
        drag(swipe, .began, 12)
        await program.settle()
        drag(swipe, .changed, 200)
        drag(swipe, .changed, 60, speed: -200)
        drag(swipe, .ended, 60, speed: -200)
        await until { swipe.transition == nil }
        drag(swipe, .began, 12)
        await program.settle()
        drag(swipe, .changed, 300)
        drag(swipe, .cancelled, 300)
        await until { swipe.transition == nil }
        XCTAssertEqual(program.calls, ["asked", "asked"])
        XCTAssertFalse(view.subviews.contains { $0 is TerminalBackTransition })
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
        XCTAssertNil(swipe.transition)
        drag(swipe, .ended, 90)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked"])
        XCTAssertNil(swipe.transition)
        XCTAssertEqual(windowSwipes, 1, "it is the swipe to the window before")

        drag(swipe, .began, 12)
        drag(swipe, .ended, 40)
        drag(swipe, .began, 45, speed: 700)
        drag(swipe, .ended, 45, speed: 700)
        await until { windowSwipes > 1 }
        XCTAssertEqual(windowSwipes, 2, "one let go early isn't, a flick is")
    }

    @MainActor
    func testAFlickOverBeforeTheAnswerGoesBack() async {
        let program = Program()
        let (_, swipe) = interaction(program)
        drag(swipe, .began, 45, speed: 1_200)
        drag(swipe, .ended, 45, speed: 1_200)
        await until { program.calls == ["asked", "went"] }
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
        await until { swipe.transition == nil }
        XCTAssertEqual(program.calls, ["asked"])
    }

    @MainActor
    func testAProgramThatStaysGetsItsPageBack() async {
        let program = Program()
        program.goes = false
        let (view, swipe) = interaction(program)
        drag(swipe, .began, 12)
        await program.settle()
        drag(swipe, .ended, 250)
        await until { swipe.transition == nil }
        XCTAssertEqual(program.calls, ["asked", "went"])
        XCTAssertFalse(view.subviews.contains { $0 is TerminalBackTransition })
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
            drag(swipe, .ended, 200)
            await program.settle()
        }
        XCTAssertEqual(program.calls, ["asked", "went"])
        await until { swipe.transition == nil }
        await program.settle()
        XCTAssertEqual(windowSwipes, 0)
        drag(swipe, .began, 12)
        await program.settle()
        XCTAssertEqual(program.calls, ["asked", "went", "asked"])
    }

    @MainActor
    func testAStalledLinkUncoversTheTerminalAgain() async {
        let program = Program()
        program.stalls = true
        let (view, swipe) = interaction(program)
        drag(swipe, .began, 12)
        await program.settle()
        drag(swipe, .ended, 200)
        await program.settle()
        XCTAssertNotNil(swipe.transition)
        await until { swipe.transition == nil }
        XCTAssertEqual(program.calls, ["asked", "went"])
        XCTAssertFalse(view.subviews.contains { $0 is TerminalBackTransition })
    }

    @MainActor
    func testAnAnswerThatComesTooLateSendsNothing() async {
        let program = Program()
        program.answersAfter = TerminalBackSwipeInteraction.patience + 0.3
        let (_, swipe) = interaction(program)
        drag(swipe, .began, 45, speed: 1_200)
        drag(swipe, .ended, 45, speed: 1_200)
        try? await Task.sleep(for: .seconds(TerminalBackSwipeInteraction.patience + 0.8))
        XCTAssertEqual(program.calls, ["asked"])
        XCTAssertNil(swipe.transition)
    }

    // MARK: The page beneath

    /// With the keyboard up the terminal has fewer rows than when its picture was taken.
    @MainActor
    func testThePictureLiesFromTheTopWhateverTheRows() async throws {
        let program = Program()
        for (rows, columns, fits) in [(300, 400, true), (200, 400, true), (600, 400, true), (300, 390, false)] {
            let pictures = TerminalBackPictures(folder: nil)
            pictures.keep(GhosttyIOSurfaceFrame(width: 400, height: 300, bytesPerRow: 1_600, bytes: Data(count: 480_000)), program.key)
            let terminal = CALayer()
            terminal.contents = try XCTUnwrap(IOSurface(properties: [
                .width: columns, .height: rows, .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
            ]))
            let (_, swipe) = interaction(program, pictures: pictures) { _ in
                (terminal, CGRect(x: 8, y: 4, width: 200, height: CGFloat(rows) / 2))
            }
            drag(swipe, .began, 12)
            await program.settle()
            XCTAssertNotNil(swipe.transition)
            XCTAssertEqual(
                swipe.transition?.pictureBeneath, fits ? CGRect(x: 8, y: 4, width: 200, height: 150) : nil, "\(columns)x\(rows)"
            )
        }
    }

    @MainActor
    func testOnlyTheScreenGoingBackLeadsToIsKept() async throws {
        let program = Program()
        let terminal = CALayer()
        terminal.contents = try XCTUnwrap(IOSurface(properties: [
            .width: 40, .height: 30, .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
        ]))
        let pictures = TerminalBackPictures(folder: nil)
        let (_, swipe) = interaction(program, pictures: pictures) { _ in (terminal, .zero) }
        swipe.touchDown(at: CGPoint(x: 200, y: 300))
        await program.settle()
        XCTAssertNil(pictures.picture(program.key), "a session")

        program.isThere = true
        let (_, next) = interaction(program, pictures: pictures) { _ in (terminal, .zero) }
        next.touchDown(at: CGPoint(x: 200, y: 300))
        await program.settle()
        XCTAssertEqual(pictures.picture(program.key)?.width, 40)
    }

    @MainActor
    func testThePictureOutlivesTheApp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (first, second) = (UUID(), UUID())
        let frame = GhosttyIOSurfaceFrame(width: 4, height: 3, bytesPerRow: 16, bytes: Data(repeating: 0x7f, count: 48))
        let pictures = TerminalBackPictures(folder: folder)
        pictures.keep(frame, first)
        XCTAssertEqual(pictures.picture(first)?.width, 4)
        XCTAssertNil(pictures.picture(second))
        await pictures.work?.value

        let next = TerminalBackPictures(folder: folder)
        XCTAssertNil(next.picture(first))
        next.load(first)
        await next.work?.value
        XCTAssertEqual(next.picture(first)?.height, 3)
        next.keep(frame, second)
        await next.work?.value
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["\(second.uuidString).png"], "only the last")
        next.forget()
        await next.work?.value
        XCTAssertNil(next.picture(second))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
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
        var goes = true
        var isThere = false
        /// The link: going back never gets an answer, or the first question gets it only after a time.
        var stalls = false
        var answersAfter: TimeInterval = 0
        private(set) var calls: [String] = []
        let key = UUID()

        var back: TerminalProgramBack {
            TerminalProgramBack(
                key: key,
                isOffered: { @MainActor _ in
                    self.calls.append("asked")
                    if self.answersAfter > 0 { try? await Task.sleep(for: .seconds(self.answersAfter)) }
                    return self.isOffered
                },
                go: { @MainActor _ in
                    self.calls.append("went")
                    if self.stalls { try? await Task.sleep(for: .seconds(60)) }
                    return self.goes
                },
                isThere: { @MainActor _ in self.isThere || self.calls.last == "went" }
            )
        }

        /// The interaction's tasks run on the main actor, which this gives up until they have.
        func settle() async {
            for _ in 0 ..< 20 { await Task.yield() }
        }
    }

    @MainActor
    private func until(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    @MainActor
    private func interaction(
        _ program: Program?,
        pictures: TerminalBackPictures = TerminalBackPictures(folder: nil),
        picture: @escaping (UUID) -> (layer: CALayer, frame: CGRect)? = { _ in nil }
    ) -> (UIView, TerminalBackSwipeInteraction) {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 700))
        // The interaction doesn't hold it, and without it there is no width to be over.
        addTeardownBlock { @MainActor in _ = view }
        let surface = UUID()
        let swipe = TerminalBackSwipeInteraction(view: view, pictures: pictures, scene: .init(
            page: { UIView() }, surfaceID: { _ in surface }, picture: picture, colors: { (.black, .gray) }
        ))
        swipe.programBack = program?.back
        return (view, swipe)
    }

    @MainActor
    private func drag(_ swipe: TerminalBackSwipeInteraction, _ state: UIGestureRecognizer.State, _ x: CGFloat, speed: CGFloat = 0) {
        if state == .began { swipe.touchDown(at: CGPoint(x: 5, y: 300)) }
        swipe.follow(state, to: CGPoint(x: 5 + x, y: 300), speed: speed)
    }
}
