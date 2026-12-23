import IOSurface
import UIKit
import XCTest
@testable import Remux

final class GhosttyRowShiftTests: XCTestCase {
    /// A screen of a program: `text` rows from line `top`, then an input line and a status that stay.
    private func screen(top: Int, text: Int = 20, status: UInt64 = 9_001) -> [UInt64] {
        (0 ..< text).map { UInt64(1_000 + top + $0) } + [0, 9_000, status]
    }

    func testAMoveIsFoundWithTheRowsThatStayLeftOut() {
        // Six rows older: the text moves down the screen.
        XCTAssertEqual(
            GhosttyRowShift.find(from: screen(top: 50), to: screen(top: 44), expected: 6, blank: 0),
            GhosttyRowShift(region: 0 ..< 20, rows: 6)
        )
        XCTAssertEqual(
            GhosttyRowShift.find(from: screen(top: 44), to: screen(top: 50), expected: -6, blank: 0),
            GhosttyRowShift(region: 0 ..< 20, rows: -6)
        )
    }

    func testAPartOfAJumpIsFoundAsFarAsItGot() {
        XCTAssertEqual(GhosttyRowShift.find(from: screen(top: 50), to: screen(top: 46), expected: 6, blank: 0)?.rows, 4)
    }

    func testRowsThatChangeOnTheirOwnDontHideAMove() {
        var moved = screen(top: 44, status: 9_002)
        moved[9] = 77
        XCTAssertEqual(
            GhosttyRowShift.find(from: screen(top: 50), to: moved, expected: 6, blank: 0),
            GhosttyRowShift(region: 0 ..< 20, rows: 6)
        )
    }

    func testNothingIsFoundWhereNothingMoved() {
        XCTAssertNil(GhosttyRowShift.find(from: screen(top: 50), to: screen(top: 50), expected: 6, blank: 0))
        XCTAssertNil(GhosttyRowShift.find(from: screen(top: 50), to: screen(top: 50, status: 1), expected: 6, blank: 0))
        XCTAssertNil(GhosttyRowShift.find(from: screen(top: 50), to: screen(top: 400), expected: 6, blank: 0))
    }

    /// The answer to a report a later one takes back comes the other way than expected, or when nothing is, and a program
    /// may jump further than it does as a rule.
    func testAMoveNobodyExpectedIsFoundWhenMostOfTheTextMadeIt() {
        for expected in [-6, 0, 3] {
            XCTAssertEqual(
                GhosttyRowShift.find(from: screen(top: 50), to: screen(top: 44), expected: expected, blank: 0),
                GhosttyRowShift(region: 0 ..< 20, rows: 6),
                "expected \(expected)"
            )
        }
        // Three rows of the old text in a new one are a coincidence, unless they are where they were expected.
        var other = screen(top: 400)
        other.replaceSubrange(6 ..< 9, with: screen(top: 50)[0 ..< 3])
        XCTAssertNil(GhosttyRowShift.find(from: screen(top: 50), to: other, expected: -6, blank: 0))
        XCTAssertEqual(GhosttyRowShift.find(from: screen(top: 50), to: other, expected: 6, blank: 0)?.rows, 6)
    }

    func testRowsThatAreAllAlikeHaventMovedWhenAnotherRowChanges() {
        let table = [UInt64](repeating: 7, count: 20)
        for expected in [0, 6, -6] {
            XCTAssertNil(GhosttyRowShift.find(from: table + [0, 1], to: table + [0, 2], expected: expected, blank: 0))
        }
    }

    func testBlankRowsAloneArentAMove() {
        let blank = [UInt64](repeating: 0, count: 20)
        XCTAssertNil(GhosttyRowShift.find(from: blank + [1, 2], to: blank + [1, 3], expected: 6, blank: 0))
    }
}

final class GhosttyStepScrollTests: XCTestCase {
    /// A program that moves six rows a report and, as Claude Code does, takes a turn's first report for a bounce.
    private struct Program {
        var passesOverTurns = true
        private var last: (direction: Int, time: TimeInterval)?

        init(passesOverTurns: Bool = true) {
            self.passesOverTurns = passesOverTurns
        }

        mutating func rows(for reports: Int, at now: TimeInterval) -> Int {
            guard reports != 0 else { return 0 }
            let direction = reports.signum()
            let turned = last.map { $0.direction != direction && now - $0.time < 1.5 } ?? false
            last = (direction, now)
            return (turned && passesOverTurns ? reports - direction : reports) * 6
        }
    }

    func testReportsGoOutAheadOfTheFingerAndTheTextStaysWithIt() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        XCTAssertEqual(scroll.move(by: 0.1, at: 0), 1, "the first jump is asked for as the finger starts")
        scroll.arrive(6, at: 0.02)
        var sent = 1
        var now = 0.02
        for _ in 0 ..< 290 {
            now += 0.01
            let reports = scroll.move(by: 0.1, at: now)
            sent += reports
            scroll.arrive(reports * 6, at: now)
            XCTAssertEqual(scroll.position(at: now), scroll.finger, accuracy: 0.0001)
            XCTAssertGreaterThanOrEqual(Double(scroll.arrived), scroll.finger + GhosttyStepScroll.lead - 0.0001)
            XCTAssertLessThan(Double(scroll.arrived), scroll.finger + GhosttyStepScroll.lead + 6)
        }
        XCTAssertEqual(scroll.finger, 29.1, accuracy: 0.001)
        XCTAssertEqual(sent, 6)
    }

    func testATremblingFingerSendsNothingAndATurnDoes() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.arrive(scroll.move(by: 5, at: 0) * 6, at: 0)
        XCTAssertEqual(scroll.arrived, 12)
        for step in 0 ..< 20 {
            XCTAssertEqual(scroll.move(by: step.isMultiple(of: 2) ? -0.4 : 0.4, at: 0.1), 0)
        }
        XCTAssertEqual(scroll.move(by: -1.2, at: 0.2), -3, "two jumps, and the report a program may pass over")
        XCTAssertEqual(scroll.requested, 0)
    }

    func testATurnAfterAWhileNeedsNoReportMore() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.arrive(scroll.move(by: 5, at: 0) * 6, at: 0)
        XCTAssertEqual(scroll.move(by: -1.2, at: 1.6), -2)
    }

    /// The last report counts for the next scroll too, which starts from nothing otherwise.
    func testAScrollTheOtherWaySoonAfterTheLastOneIsATurn() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        XCTAssertEqual(scroll.move(by: 1, at: 0), 1)
        scroll.restart()
        XCTAssertEqual(scroll.move(by: -1, at: 1), -2)
        XCTAssertEqual(scroll.requested, -6)
    }

    func testAProgramThatTakesEveryReportOfATurnIsFollowed() {
        var program = Program(passesOverTurns: false)
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.arrive(program.rows(for: scroll.move(by: 7.6, at: 0), at: 0), at: 0)
        XCTAssertEqual(scroll.arrived, 12)
        let rows = program.rows(for: scroll.land(velocity: 0, at: 0.5), at: 0.5)
        XCTAssertEqual(rows, -12)
        XCTAssertEqual(scroll.expected, -12)
        // One jump may come in two pictures.
        scroll.arrive(-6, at: 0.52)
        XCTAssertEqual(scroll.expected, -6)
        scroll.arrive(-4, at: 0.53)
        XCTAssertEqual(scroll.expected, -2)
        scroll.arrive(-2, at: 0.54)
        XCTAssertEqual(scroll.outstanding, 0)
        XCTAssertTrue(scroll.isAtRest(at: 1.5))
        XCTAssertEqual(scroll.position(at: 1.5), 0, accuracy: 0.02)
    }

    func testTheTextRestsOnAStopOfTheProgram() {
        for travel in stride(from: 0.5, through: 14, by: 0.5) {
            var program = Program()
            var scroll = GhosttyStepScroll(rowsPerReport: 6)
            scroll.arrive(program.rows(for: scroll.move(by: travel, at: 0), at: 0), at: 0)
            scroll.arrive(program.rows(for: scroll.land(velocity: 0, at: 0.1), at: 0.1), at: 0.1)
            XCTAssertEqual(scroll.outstanding, 0, "travel \(travel)")
            XCTAssertEqual(scroll.requested % 6, 0)
            XCTAssertLessThanOrEqual(abs(Double(scroll.requested) - travel), 3, "travel \(travel)")
            XCTAssertEqual(scroll.position(at: 0.1), travel, accuracy: 0.0001, "it jumped as the finger let go")
            XCTAssertFalse(scroll.isAtRest(at: 0.1) && scroll.requested != Int(travel))
            XCTAssertTrue(scroll.isAtRest(at: 1.5))
        }
    }

    func testACoastLandsAheadAndKeepsItsSpeed() {
        for velocity in [16.0, 9, 5, -5, -9, -16] {
            var program = Program()
            var scroll = GhosttyStepScroll(rowsPerReport: 6)
            scroll.arrive(program.rows(for: scroll.move(by: velocity > 0 ? 20.5 : -20.5, at: 0), at: 0), at: 0)
            let from = scroll.finger
            scroll.arrive(program.rows(for: scroll.land(velocity: velocity, at: 0), at: 0), at: 0)
            XCTAssertEqual(scroll.outstanding, 0, "velocity \(velocity)")
            XCTAssertGreaterThan((Double(scroll.requested) - from) * velocity, 0, "it turned back at \(velocity)")
            let early = (scroll.position(at: 0.01) - from) / 0.01
            XCTAssertGreaterThan(early / velocity, 0.6, "it braked at \(velocity)")
            XCTAssertLessThan(early / velocity, 1.7, "it leapt at \(velocity)")
        }
    }

    func testTheTextStopsWhereTheProgramHasNoMore() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        _ = scroll.move(by: 8, at: 0)
        scroll.arrive(4, at: 0.05)
        XCTAssertEqual(scroll.outstanding, 8)
        XCTAssertEqual(scroll.position(at: 1), 4, accuracy: 0.0001)
        XCTAssertEqual(scroll.outstanding, 0)
        // The way back starts at once from there.
        XCTAssertLessThan(scroll.move(by: -1.1, at: 1.1), 0)
    }

    /// After a stall all of what was asked for comes in one picture, which has to share rows with the one before.
    func testAProgramThatDoesntAnswerIsAskedForNoMoreThanAPictureCanShow() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        var sent = 0
        for step in 1 ... 30 { sent += scroll.move(by: 1, at: Double(step) * 0.01) }
        XCTAssertEqual(sent, 3)
        XCTAssertEqual(scroll.outstanding, GhosttyStepScroll.mostOutstanding)
        scroll.arrive(18, at: 0.31)
        XCTAssertEqual(scroll.move(by: 1, at: 0.32), 3, "it went on once the program answered")
    }

    func testReportsGoOutEarlierWhenAnswersTakeLonger() {
        /// The rows asked for ahead of a finger at 50 rows a second, for a program that answers after `delay`.
        func ahead(delay: TimeInterval) -> Double {
            var scroll = GhosttyStepScroll(rowsPerReport: 6)
            var answers: [(at: TimeInterval, rows: Int)] = []
            var least = Double.infinity
            for step in 1 ... 100 {
                let now = Double(step) * 0.01
                while let next = answers.first, next.at <= now {
                    scroll.arrive(next.rows, at: now)
                    answers.removeFirst()
                }
                let reports = scroll.move(by: 0.5, at: now)
                if reports != 0 { answers.append((now + delay, reports * 6)) }
                if step > 50 { least = min(least, Double(scroll.requested) - scroll.finger) }
            }
            return least
        }
        XCTAssertEqual(ahead(delay: 0.01), GhosttyStepScroll.lead, accuracy: 0.6)
        XCTAssertGreaterThanOrEqual(ahead(delay: 0.1), 4.9, "the text would wait for each jump")
    }

    /// Claude Code jumps nine rows and more when reports come fast.
    func testAJumpLongerThanAskedForIsFollowed() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        XCTAssertEqual(scroll.move(by: 1, at: 0), 1)
        scroll.arrive(9, at: 0.02)
        XCTAssertEqual(scroll.outstanding, 0)
        XCTAssertEqual(scroll.position(at: 0.02), 1, accuracy: 0.0001, "the text left the finger")
        _ = scroll.land(velocity: 0, at: 0.1)
        XCTAssertEqual(scroll.requested, 3, "it rests on the stop nearest to the finger, counted from where it is")
    }

    /// New output moves a program's text with no report on its way: a text at rest goes along, one under a finger stays.
    func testNewOutputTakesTheTextAlongOnceTheFingerIsGone() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.arrive(scroll.move(by: 3, at: 0) * 6, at: 0.01)
        scroll.arrive(-1, at: 1)
        XCTAssertEqual(scroll.position(at: 1), 3, accuracy: 0.0001)
        XCTAssertEqual(scroll.outstanding, 0)
        scroll.arrive(scroll.land(velocity: 0, at: 1.1) * 6, at: 1.11)
        for line in 1 ... 5 { scroll.arrive(-1, at: 2 + Double(line) * 0.1) }
        XCTAssertEqual(scroll.outstanding, 0)
        XCTAssertEqual(scroll.position(at: 3.5), Double(scroll.arrived), accuracy: 0.02)
        XCTAssertTrue(scroll.isAtRest(at: 3.5))
    }

    func testAFingerCatchesTextComingToRestWhereItIs() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        var program = Program()
        scroll.arrive(program.rows(for: scroll.move(by: 20, at: 0), at: 0), at: 0)
        scroll.arrive(program.rows(for: scroll.land(velocity: 12, at: 0), at: 0), at: 0)
        let there = scroll.position(at: 0.2)
        scroll.grab(at: 0.2)
        XCTAssertNil(scroll.landing)
        XCTAssertEqual(scroll.position(at: 0.2), there, accuracy: 0.0001)
    }
}

@MainActor
final class GhosttyStepScrollViewTests: XCTestCase {
    private static let cell = 10

    /// A terminal's picture: twenty rows of text from line `top`, each its own color, over an input line.
    private func picture(top: Int) throws -> IOSurface {
        let rows = (0 ..< 20).map { UInt32(1_000 + top + $0) } + [0, 9_000]
        let surface = try XCTUnwrap(IOSurface(properties: [
            .width: 16,
            .height: rows.count * Self.cell,
            .bytesPerElement: 4,
            .pixelFormat: 0x4247_5241,
        ]))
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        for y in 0 ..< rows.count * Self.cell {
            let line = (surface.baseAddress + y * surface.bytesPerRow).assumingMemoryBound(to: UInt32.self)
            for x in 0 ..< 16 { line[x] = rows[y / Self.cell] }
        }
        return surface
    }

    private func grabbed(_ layer: CALayer) -> GhosttyStepScrollView {
        let view = GhosttyStepScrollView(frame: .zero)
        view.grab(layer: layer, cellPixels: Self.cell, displayScale: 1)
        return view
    }

    private func waitForEnd(of view: GhosttyStepScrollView) async throws {
        for _ in 0 ..< 300 where view.isActive { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(view.isActive, "the scroll never ended")
        XCTAssertTrue(view.isHidden)
    }

    func testAScrollOfAProgramWithNothingMoreToShowEnds() async throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        XCTAssertGreaterThan(view.move(by: 2), 0)
        _ = view.land(velocity: 0)
        XCTAssertTrue(view.isHidden, "nothing moved, so there is nothing to lay over the terminal")
        try await waitForEnd(of: view)
    }

    func testAScrollEndsOnThePictureTheProgramStoppedAt() async throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        XCTAssertEqual(view.move(by: 2.9), 1)
        layer.contents = try picture(top: 46)
        layer.contents = try picture(top: 44)
        XCTAssertFalse(view.isHidden)
        XCTAssertEqual(view.frame, CGRect(x: 0, y: 0, width: 16, height: 200), "it covers the rows that scroll alone")
        _ = view.land(velocity: 0)
        try await waitForEnd(of: view)
    }

    /// Where the text on the screen is, in rows from where it was on the picture of line 50; positive for older.
    private func shown(by view: GhosttyStepScrollView, on picture: Int) throws -> Double {
        XCTAssertFalse(view.isHidden, "the terminal's own picture shows")
        let newest = try XCTUnwrap(view.layer.sublayers?.last)
        return Double(50 - picture) + Double(newest.frame.minY) / Double(Self.cell)
    }

    /// Four swipes of a screen recording, each shorter than the way to the program and back. The finger is gone, and its
    /// report taken back, before the picture that answers the report is here. The text jumped four rows and slid back.
    func testAnAnswerToAReportTakenBackDoesntShow() async throws {
        let swipes: [(second: Double, direction: Double, touch: Int, answer: Int)] = [
            (2.88, -1, 70, 42), (5.20, 1, 30, 84), (7.62, -1, 90, 25), (12.63, 1, 90, 25),
        ]
        for swipe in swipes {
            let name = "the swipe at \(swipe.second) s"
            let layer = CALayer()
            layer.contents = try picture(top: 50)
            let view = grabbed(layer)
            XCTAssertEqual(view.move(by: swipe.direction * 0.6), Int(swipe.direction), name)
            try await Task.sleep(for: .milliseconds(swipe.touch))
            XCTAssertEqual(view.land(velocity: 0), -2 * Int(swipe.direction), name)
            try await Task.sleep(for: .milliseconds(swipe.answer))
            // The program draws four rows of the jump, and goes back when it reads the next reports.
            let there = 50 - 4 * Int(swipe.direction)
            layer.contents = try picture(top: there)
            XCTAssertLessThan(try abs(shown(by: view, on: there)), 0.7, name)
            try await Task.sleep(for: .milliseconds(8))
            layer.contents = try picture(top: 50)
            XCTAssertLessThan(try abs(shown(by: view, on: 50)), 0.7, name)
            try await waitForEnd(of: view)
        }
    }

    /// A scroll goes on without its view when the pane changes its size under the finger. The next one starts clean.
    func testAScrollAfterOneThatLostItsViewStartsFromWhereTheTextIs() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        _ = view.move(by: 1)
        view.cancel()
        for _ in 0 ..< 20 { _ = view.move(by: 1) }
        _ = view.land(velocity: 10)

        view.grab(layer: layer, cellPixels: Self.cell, displayScale: 1)
        XCTAssertEqual(view.move(by: 1), 1)
        layer.contents = try picture(top: 46)
        XCTAssertLessThan(try abs(shown(by: view, on: 46)), 1.1)
        view.cancel()
    }

    /// The first jump of a scroll may come after the finger has gone some rows: the text sets out from where it was.
    func testAFirstJumpThatComesLateDoesntShowAtOnce() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        XCTAssertEqual(view.move(by: 2.9), 1)
        layer.contents = try picture(top: 44)
        let newest = try XCTUnwrap(view.layer.sublayers?.last)
        // Six rows up shows the old text where it was; the finger is 2.9 rows further.
        XCTAssertLessThan(newest.frame.minY, -50)
        view.cancel()
    }
}
