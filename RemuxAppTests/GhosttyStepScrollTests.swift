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

    /// A touch on text that still moves stops it, and is no tap on it, also while the last rows of a coast are ours.
    func testTheTextCountsAsMovingUntilItIsAllButAtRest() {
        var program = Program()
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.arrive(program.rows(for: scroll.move(by: 20, at: 0), at: 0), at: 0)
        XCTAssertFalse(scroll.isComingToRest(at: 0), "a finger holds it")
        scroll.arrive(program.rows(for: scroll.land(velocity: 16, at: 0), at: 0), at: 0)
        XCTAssertTrue(scroll.isComingToRest(at: 0.1))
        XCTAssertTrue(scroll.isComingToRest(at: 0.5))
        XCTAssertFalse(scroll.isComingToRest(at: 3))
    }

    /// Output that keeps coming after a scroll moves the text too, and a tap on it is meant for it.
    func testTextThatGoesAlongWithNewOutputDoesntCountAsMoving() {
        var program = Program()
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.arrive(program.rows(for: scroll.move(by: 6, at: 0), at: 0), at: 0)
        scroll.arrive(program.rows(for: scroll.land(velocity: 0, at: 0), at: 0), at: 0)
        scroll.arrive(-2, at: 2)
        XCTAssertGreaterThan(abs(scroll.position(at: 2) - Double(scroll.arrived)), 1)
        XCTAssertFalse(scroll.isComingToRest(at: 2))
    }

    /// A drag there and back over a program with nothing to scroll: the way back stops at where the program is, and it
    /// waited forever for a picture that shows the way there.
    func testADragThereAndBackOverAProgramThatDoesntScrollEnds() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        scroll.mostOutstanding = 12
        var now = 0.0
        for step in [1.5, 1.5, 1.5, 1.5, -2.0, -2, -2, -2, -2, -2] {
            now += 0.02
            _ = scroll.move(by: step, at: now)
        }
        _ = scroll.land(velocity: 0, at: now)
        for _ in 0 ..< 300 {
            now += 0.01
            _ = scroll.position(at: now)
            _ = scroll.send(at: now)
        }
        XCTAssertTrue(scroll.isAtRest(at: now))
    }

    func testACoastLandsAheadAndKeepsItsSpeed() {
        for velocity in [16.0, 9, 5, -5, -9, -16] {
            var program = Program()
            var scroll = GhosttyStepScroll(rowsPerReport: 6)
            scroll.arrive(program.rows(for: scroll.move(by: velocity > 0 ? 20.5 : -20.5, at: 0), at: 0), at: 0)
            let from = scroll.finger
            scroll.arrive(program.rows(for: scroll.land(velocity: velocity, at: 0), at: 0), at: 0)
            // The rest of the reports go out one burst after the other.
            for step in 1 ... 6 {
                let now = Double(step) * GhosttyStepScroll.pace
                scroll.arrive(program.rows(for: scroll.send(at: now), at: now), at: now)
            }
            XCTAssertEqual(scroll.outstanding, 0, "velocity \(velocity)")
            XCTAssertEqual(scroll.landing?.to, scroll.arrived, "velocity \(velocity)")
            XCTAssertGreaterThan((Double(scroll.requested) - from) * velocity, 0, "it turned back at \(velocity)")
            let early = (scroll.position(at: 0.01) - from) / 0.01
            XCTAssertGreaterThan(early / velocity, 0.6, "it braked at \(velocity)")
            XCTAssertLessThan(early / velocity, 1.7, "it leapt at \(velocity)")
        }
    }

    /// A thumb's flick is over before the scroll view moves for the first time, so all of its way is coast. It was taken
    /// for a finger that had stopped, and the text went back to where it came from. The first move and the way left are
    /// those of flicks of 45 to 90 points in the simulator, and shorter ones.
    func testAFlickThatIsGoneBeforeItsFirstMoveCoastsAllItsWay() {
        let flicks = [(1.31, 38.8), (-0.42, -28.5), (2.06, 40.0), (1.1, 6.5), (-1.2, -2.0)]
        for (first, way) in flicks {
            let direction = first.sign == .plus ? 1 : -1
            var program = Program()
            var scroll = GhosttyStepScroll(rowsPerReport: 6)
            var answers: [(at: TimeInterval, rows: Int)] = []
            var left = way
            var now = 0.0
            var shown = 0.0
            var isFirst = true
            while now < 6 {
                while let next = answers.first, next.at <= now {
                    scroll.arrive(next.rows, at: now)
                    answers.removeFirst()
                }
                if scroll.landing == nil {
                    let rows = isFirst ? first : left * (1 - exp(-1.0 / 120 / GhosttyStepScroll.coastTime))
                    if !isFirst { left -= rows }
                    isFirst = false
                    var reports = scroll.move(by: rows, left: left, at: now)
                    let velocity = left / GhosttyStepScroll.coastTime
                    if scroll.shouldLand(velocity: velocity) { reports += scroll.land(velocity: velocity, at: now) }
                    XCTAssertGreaterThanOrEqual(reports * direction, 0, "it took a report back in the flick of \(first)")
                    if reports != 0 { answers.append((now + 0.06, program.rows(for: reports, at: now))) }
                }
                let position = scroll.position(at: now)
                XCTAssertGreaterThanOrEqual((position - shown) * Double(direction), 0, "the flick of \(first) turned back")
                if now > 0.07 {
                    XCTAssertGreaterThanOrEqual(
                        (Double(scroll.arrived) - position) * Double(direction), -0.02, "the flick of \(first) had to wait"
                    )
                }
                shown = position
                now += 1.0 / 120
            }
            XCTAssertTrue(scroll.isAtRest(at: now), "the flick of \(first)")
            XCTAssertEqual(shown, first + way, accuracy: 6, "the flick of \(first)")
            XCTAssertGreaterThan(shown * Double(direction), 5.9, "the flick of \(first) went nowhere")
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

    /// A coast at 100 rows a second whose program answers after 20 ms, with `end` rows of text left and the answer to what
    /// was asked for from `lateFrom` on coming `late`. The result is where the text is in each picture, and when it bounced.
    private func coast(
        end: Int, speed: Double? = nil, stood: TimeInterval = 0, lateFrom: TimeInterval = .infinity, late: TimeInterval = 0,
        link: TimeInterval = 0.02
    ) -> (places: [Double], bounced: TimeInterval?, scroll: GhosttyStepScroll) {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        var answers: [(at: TimeInterval, rows: Int)] = []
        var program = 0, left = 50.0, now = 0.0, places: [Double] = [], bounced: TimeInterval?
        while now < 6 {
            while let next = answers.first, next.at <= now {
                if next.rows != 0 { scroll.arrive(next.rows, at: now) }
                answers.removeFirst()
            }
            var reports = 0
            if scroll.landing == nil {
                let rows = left * (1 - exp(-1.0 / 120 / GhosttyStepScroll.coastTime))
                left -= rows
                reports = scroll.move(by: rows, left: left, at: now)
                let velocity = left / GhosttyStepScroll.coastTime
                let shown = min(scroll.finger, Double(scroll.arrived))
                if scroll.bounce(velocity: velocity, shown: shown, speed: speed ?? velocity, stood: stood, at: now) {
                    bounced = now
                } else if scroll.shouldLand(velocity: velocity) {
                    reports += scroll.land(velocity: velocity, at: now)
                }
            } else {
                reports = scroll.send(at: now)
            }
            let rows = min(program + reports * 6, end) - program
            program += rows
            if reports != 0 { answers.append((now + link + (now >= lateFrom ? late : 0), rows)) }
            let place = scroll.position(at: now)
            places.append(scroll.isPastEnd ? place : min(place, Double(scroll.arrived)))
            now += 1.0 / 120
        }
        return (places, bounced, scroll)
    }

    func testACoastGoesPastTheEndOfTheTextAndComesBack() throws {
        for end in [24, 29, 31, 34] {
            let (places, bounced, scroll) = coast(end: end)
            let at = try XCTUnwrap(bounced, "it stopped dead at \(end)")
            // iOS goes about 0.037 of the speed past it, and the text came at 100 rows a second less what the way took.
            let furthest = try XCTUnwrap(places.max()) - Double(end)
            XCTAssertGreaterThan(furthest, 1, "\(end)")
            XCTAssertLessThan(furthest, 3.7, "\(end)")
            let first = try XCTUnwrap(places.firstIndex { $0 > Double(end) - 0.5 })
            XCTAssertLessThan(at - Double(first) / 120, 0.05, "it stood at the end of \(end) before it went on")
            XCTAssertEqual(try XCTUnwrap(places.last), Double(end), accuracy: 0.01)
            for (one, next) in zip(places, places.dropFirst()) where one > Double(end) - 12 {
                XCTAssertLessThan(abs(next - one), 1.2, "it jumped at the end of \(end)")
            }
            XCTAssertEqual(scroll.requested, end, "it still waits for more")
            XCTAssertTrue(scroll.isAtRest(at: 6))
        }
    }

    /// Text that is still catching up with a late jump creeps to the end, however fast its coast is.
    func testTheTextGoesPastTheEndAsFastAsItCame() throws {
        let places = coast(end: 31, speed: 10).places
        XCTAssertEqual(try XCTUnwrap(places.max()) - 31, 0.37, accuracy: 0.05)
        // From a standstill it would be a jump.
        XCTAssertNil(coast(end: 31, stood: 0.06).bounced)
    }

    func testACoastDoesntBounceWhereThereIsMoreText() {
        XCTAssertNil(coast(end: 1_000).bounced)
        XCTAssertNil(coast(end: 1_000, link: 0.15).bounced, "a slow link was taken for the end")
        XCTAssertNil(coast(end: 1_000, lateFrom: 0.1, late: 0.04).bounced, "a late answer was taken for the end")
    }

    /// An answer so late that the text has run out is taken for the end; once it comes, the coast goes on all its way.
    func testACoastGoesOnWhenTheAnswerWasOnlyLate() throws {
        let (places, bounced, scroll) = coast(end: 1_000, lateFrom: 0.1, late: 0.25)
        XCTAssertNotNil(bounced)
        XCTAssertGreaterThan(try XCTUnwrap(places.last), 38, "the flick died")
        XCTAssertTrue(scroll.isAtRest(at: 6))
    }

    func testAFlickThatIsNeverAnsweredDoesntBounce() {
        // The Wi-Fi may be asleep, or the text was at its end from the start.
        XCTAssertNil(coast(end: 0).bounced)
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
        // At least what the finger goes until the next burst may be sent and is answered.
        XCTAssertGreaterThanOrEqual(ahead(delay: 0.01), 50 * (0.01 + GhosttyStepScroll.pace))
        XCTAssertGreaterThanOrEqual(ahead(delay: 0.1), 50 * 0.1, "the text would wait for each jump")
    }

    /// Claude Code as it was measured: six rows for a report, and more for each one that comes within 40 ms of the last. It
    /// draws three quarters of what is left at a time.
    private struct FasterWheel {
        private var pace = 6.0
        private var last = -1.0
        private(set) var isFaster = false

        mutating func pictures(for reports: Int, at now: TimeInterval) -> [Int] {
            var left = 0
            for _ in 0 ..< abs(reports) {
                pace = now - last > 0.04 ? 6 : min(pace + 0.3, 12)
                last = now
                left += Int(pace + 0.001)
            }
            isFaster = isFaster || left > abs(reports) * 6
            var pictures: [Int] = []
            while left > 0 {
                let rows = min(left, max(4, left * 3 / 4))
                pictures.append(rows * reports.signum())
                left -= rows
            }
            return pictures
        }
    }

    /// A coast after `drag` seconds under a finger at `speed` rows a second, for a program that answers after `delay`. It is
    /// told every frame where the scroll is and what it sends, which `frame` may add to, and ends when that says so.
    private func coast(
        speed: Double,
        drag: TimeInterval = 0.05,
        delay: TimeInterval,
        _ frame: (_ now: TimeInterval, _ scroll: inout GhosttyStepScroll, _ reports: inout Int) -> Bool
    ) -> FasterWheel {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        var program = FasterWheel()
        var answers: [(at: TimeInterval, rows: Int)] = []
        var left = speed * GhosttyStepScroll.coastTime
        var now = 0.0
        while now < 4 {
            now += 1.0 / 120
            while let next = answers.first, next.at <= now {
                scroll.arrive(next.rows, at: now)
                answers.removeFirst()
            }
            var reports = 0
            if now < drag {
                reports = scroll.move(by: speed / 120, at: now)
            } else if scroll.landing == nil {
                let rows = left * (1 - exp(-1.0 / 120 / GhosttyStepScroll.coastTime))
                left -= rows
                reports = scroll.move(by: rows, left: left, at: now)
                let velocity = left / GhosttyStepScroll.coastTime
                if scroll.shouldLand(velocity: velocity) { reports += scroll.land(velocity: velocity, at: now) }
            } else {
                reports = scroll.send(at: now)
            }
            let goesOn = frame(now, &scroll, &reports)
            for (index, rows) in program.pictures(for: reports, at: now).enumerated() {
                answers.append((now + delay + Double(index) * 0.005, rows))
            }
            if !goesOn { break }
        }
        return program
    }

    /// Over a quick link each answer let the next reports go out within a few milliseconds. Claude Code took that for a
    /// faster wheel and moved further than asked, up to 38 rows in one picture, which nothing recognizes.
    func testACoastNeverTurnsTheWheelFasterThanTheProgramTakesExactly() {
        for speed in [60.0, 120, 200, 300, -300] {
            for delay in [0.004, 0.03, 0.12] {
                var waited = 0.0, end = 0.0, arrived = 0
                let program = coast(speed: speed, delay: delay) { now, scroll, _ in
                    let position = scroll.position(at: now)
                    // Once under way, an answer within the usual time leaves the text no moment without rows to show.
                    if now > 0.25 + delay, delay < 0.1 {
                        waited = max(waited, (position - Double(scroll.arrived)) * (speed < 0 ? -1 : 1))
                    }
                    (end, arrived) = (position, scroll.arrived)
                    return !scroll.isAtRest(at: now)
                }
                let name = "\(speed) rows a second, answers after \(delay) s"
                XCTAssertFalse(program.isFaster, name)
                XCTAssertLessThanOrEqual(waited, 0.05, name)
                XCTAssertEqual(end, Double(arrived), accuracy: 0.05, name)
                XCTAssertEqual(end, speed * (0.05 + GhosttyStepScroll.coastTime), accuracy: abs(speed) / 60 + 6, name)
            }
        }
    }

    /// The finger that stops a coast finds the program near the text on the screen, not at the coast's end, and the text
    /// stays under it while the program comes back, burst by burst.
    func testAFingerThatStopsACoastKeepsTheTextWhereItIs() {
        var caught: (at: TimeInterval, place: Double)?
        var furthest = 0.0
        _ = coast(speed: 200, delay: 0.006) { now, scroll, reports in
            if caught == nil, now > 0.3 {
                let shown = min(scroll.position(at: now), Double(scroll.arrived))
                caught = (now, shown)
                XCTAssertLessThan(Double(scroll.requested) - scroll.finger, 200 * 0.25, "the program ran ahead")
                scroll.grab(shown: shown)
                reports += scroll.land(velocity: 0, at: now)
            }
            if let caught { furthest = max(furthest, abs(scroll.position(at: now) - caught.place)) }
            return !scroll.isAtRest(at: now)
        }
        XCTAssertNotNil(caught)
        XCTAssertLessThanOrEqual(furthest, 3.01, "the text left the finger for more than the program's nearest stop")
    }

    /// A turn while an answer is on its way may bring the way there and back in one picture.
    func testATurnAsksForNoMoreThanAPictureCanShow() {
        var scroll = GhosttyStepScroll(rowsPerReport: 6)
        var now = 0.0
        for _ in 0 ..< 10 {
            now += 0.01
            _ = scroll.move(by: 3, at: now)
        }
        XCTAssertEqual(scroll.outstanding, GhosttyStepScroll.mostOutstanding)
        for _ in 0 ..< 20 {
            now += 0.01
            _ = scroll.move(by: -3, at: now)
        }
        XCTAssertEqual(scroll.requested, 0)
        scroll.arrive(18, at: now)
        now += 0.06
        XCTAssertEqual(scroll.move(by: -3, at: now), 0, "36 rows in one picture")
        scroll.arrive(-18, at: now + 0.01)
        XCTAssertLessThan(scroll.move(by: -3, at: now + 0.06), 0)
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
        scroll.grab(shown: there)
        XCTAssertNil(scroll.landing)
        XCTAssertEqual(scroll.position(at: 0.2), there, accuracy: 0.0001)
    }
}

@MainActor
final class GhosttyStepScrollViewTests: XCTestCase {
    private static let cell = 10

    /// A terminal's picture: rows of text from line `top`, each its own color, over an input line. With `overlaid`, a
    /// prompt covers the first of them and a button a part of the last.
    private func picture(top: Int, height: Int = 20, overlaid: Bool = false, hasBlanks: Bool = false) throws -> IOSurface {
        let rows = (0 ..< height).map { Self.text(top + $0, hasBlanks) } + [0, 9_000]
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
            for x in 0 ..< 16 { line[x] = overlaid ? Self.overlay(x, y / Self.cell, height) ?? rows[y / Self.cell] : rows[y / Self.cell] }
        }
        return surface
    }

    /// The color of a line of text; with `hasBlanks` some are as blank as the row under the text.
    private static func text(_ line: Int, _ hasBlanks: Bool) -> UInt32 {
        hasBlanks && [0, 3].contains(line % 7) ? 0 : UInt32(1_000 + line)
    }

    private static func overlay(_ x: Int, _ row: Int, _ height: Int) -> UInt32? {
        row == 0 ? 9_100 : row == height - 1 && (5 ..< 11).contains(x) ? 9_200 : nil
    }

    /// The pictures laid over each other, each with all the rows that scroll, the newest last.
    private func pictureFrames(of view: GhosttyStepScrollView) -> [CGRect] {
        frames(in: view).prefix { $0.group == 0 }.map(\.frame)
    }

    /// The layers of a view from the lowest on, where they are in it, with the number of the group they belong to.
    private func frames(in view: GhosttyStepScrollView) -> [(group: Int, layer: CALayer, frame: CGRect)] {
        (view.layer.sublayers ?? []).enumerated().flatMap { group, part in
            (part.sublayers ?? []).map { (group, $0, $0.frame.offsetBy(dx: 0, dy: part.position.y)) }
        }
    }

    /// The color on the screen at a pixel of the terminal: that of the last layer there, or of the terminal's own picture.
    private func color(_ x: Int, _ y: Int, by view: GhosttyStepScrollView, over terminal: IOSurface) -> UInt32 {
        var shown = (terminal, CGPoint(x: x, y: y))
        let point = CGPoint(x: CGFloat(x) - view.frame.minX + 0.5, y: CGFloat(y) - view.frame.minY + 0.5)
        if !view.isHidden, view.bounds.contains(point) {
            for (_, layer, frame) in frames(in: view) where frame.contains(point) {
                guard let contents = layer.contents else { continue }
                let surface = contents as! IOSurface
                let part = layer.contentsRect
                shown = (surface, CGPoint(
                    x: (part.minX + (point.x - frame.minX) / frame.width * part.width) * CGFloat(surface.width),
                    y: (part.minY + (point.y - frame.minY) / frame.height * part.height) * CGFloat(surface.height)
                ))
            }
        }
        return (shown.0.baseAddress + Int(shown.1.y) * shown.0.bytesPerRow)
            .assumingMemoryBound(to: UInt32.self)[Int(shown.1.x)]
    }

    /// Checks the whole screen: the text where the newest picture's place says it is, and what the program laid over it
    /// where the program has it, once.
    private func assertOneText(
        _ view: GhosttyStepScrollView, over terminal: IOSurface, top: Int, height: Int = 20, overlaid: Bool,
        isPromptKnown: Bool = true, hasBlanks: Bool = false, _ name: String,
        line: UInt = #line
    ) throws {
        let offset = try Int(XCTUnwrap(pictureFrames(of: view).last).minY)
        for part in view.layer.sublayers ?? [] {
            // The fade itself only shows on a screen.
            XCTAssertNotNil(part.actions?["sublayers"], "\(name): a picture that was let go of fades over the others", line: line)
        }
        for y in 0 ..< height * Self.cell {
            for x in [0, 7, 15] {
                let text = Self.text(top + Int((Double(y - offset) / Double(Self.cell)).rounded(.down)), hasBlanks)
                let isCovered = overlaid && (isPromptKnown || y >= Self.cell)
                let expected = isCovered ? Self.overlay(x, y / Self.cell, height) ?? text : text
                let shown = color(x, y, by: view, over: terminal)
                guard shown != expected else { continue }
                return XCTFail("\(name): \(shown) at \(x), \(y), not \(expected); the text is \(offset) down", line: line)
            }
        }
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
        XCTAssertEqual(try shown(by: view, on: 50), 0, accuracy: 0.001, "nothing moved")
        try await waitForEnd(of: view)
    }

    /// The reports a flick leaves go out after it, at a pace, also when the finger and its coast are gone.
    func testTheReportsThatAreLeftGoOutAtAPace() async throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50, height: 40)
        let view = grabbed(layer)
        var later: [(at: TimeInterval, reports: Int)] = []
        view.sendReports = { later.append((CACurrentMediaTime(), $0)) }
        let start = CACurrentMediaTime()
        XCTAssertEqual(view.move(by: 0.5, left: 200), 3)
        layer.contents = try picture(top: 37, height: 40)
        layer.contents = try picture(top: 32, height: 40)
        XCTAssertLessThanOrEqual(view.move(by: 0.5, left: 199.5), 1, "more than the program takes exactly at once")
        XCTAssertEqual(view.move(by: 0.5, left: 199), 0, "it didn't wait")
        for _ in 0 ..< 100 where later.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let first = try XCTUnwrap(later.first, "the rest never went out")
        XCTAssertGreaterThanOrEqual(first.at - start, GhosttyStepScroll.pace)
        XCTAssertGreaterThan(first.reports, 0)
        view.cancel()
        let count = later.count
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(later.count, count, "a scroll that is over still sends")
    }

    /// A coast runs ahead of the text shown while answers are late. A touch stops the text where it is seen.
    func testATouchStopsTheTextWhereItIsShown() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50, height: 40)
        let view = grabbed(layer)
        _ = view.move(by: 30, left: 100)
        _ = view.land(velocity: 0)
        XCTAssertEqual(view.finger, 0, accuracy: 0.001, "it went on to where the coast had it")
        view.cancel()

        layer.contents = try picture(top: 50, height: 40)
        view.grab(layer: layer, cellPixels: Self.cell, displayScale: 1)
        _ = view.move(by: 0.5, left: 8)
        _ = view.land(velocity: 16)
        XCTAssertTrue(view.isComingToRest)
        _ = view.stop()
        XCTAssertFalse(view.isComingToRest, "it still goes on after the touch")
        view.cancel()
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
        let newest = try XCTUnwrap(pictureFrames(of: view).last)
        return Double(50 - picture) + Double(newest.minY) / Double(Self.cell)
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
    func testAScrollAfterOneThatLostItsViewStartsFromWhereTheTextIs() async throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        _ = view.move(by: 1)
        view.cancel()
        for _ in 0 ..< 20 { _ = view.move(by: 1) }
        _ = view.land(velocity: 10)

        try await Task.sleep(for: .milliseconds(60))
        view.grab(layer: layer, cellPixels: Self.cell, displayScale: 1)
        XCTAssertEqual(view.move(by: 1), 1)
        layer.contents = try picture(top: 46)
        XCTAssertLessThan(try abs(shown(by: view, on: 46)), 1.1)
        view.cancel()
    }

    /// A program that runs ahead of a coast draws each jump in two pictures: the text still on the screen is in the oldest.
    func testTheTextStaysWithACoastTheProgramIsFarAheadOf() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50, height: 40)
        let view = grabbed(layer)
        XCTAssertEqual(view.move(by: 0.5, left: 40), 3)
        for top in [46, 44, 40, 38, 34, 32] {
            layer.contents = try picture(top: top, height: 40)
            XCTAssertLessThan(try shown(by: view, on: top), 1, "it jumped at the picture of line \(top)")
        }
        view.cancel()
    }

    /// A flick the other way sends the program back past the text that is still on the screen, and far beyond it. The
    /// pictures kept have to have all of that text: a gap between them shows the terminal's own picture.
    func testTheTextHasNoGapsWhenAFlickTurnsItRound() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50, height: 28)
        let view = grabbed(layer)
        _ = view.move(by: 0.5, left: 60)
        for (step, top) in [46, 44, 40, 38, 34, 32, 28, 26].enumerated() {
            layer.contents = try picture(top: top, height: 28)
            if !step.isMultiple(of: 2) { _ = view.move(by: 5, left: 60 - Double(step) * 2.5) }
        }
        view.grab(layer: layer, cellPixels: Self.cell, displayScale: 1)
        // The parts three reports are drawn in, four times: the program is 68 rows from the text shown then.
        for top in [39, 43, 44, 57, 61, 62, 75, 79, 80, 88] {
            _ = view.move(by: -0.5, left: -40)
            layer.contents = try picture(top: top, height: 28)
            XCTAssertLessThan(try abs(shown(by: view, on: top) - 20), 6, "the picture of line \(top)")
            var covered: CGFloat = 0
            for frame in pictureFrames(of: view).sorted(by: { $0.minY < $1.minY })
                where frame.minY <= covered { covered = max(covered, frame.maxY) }
            XCTAssertGreaterThanOrEqual(covered, view.bounds.height, "a gap at the picture of line \(top)")
        }
        view.cancel()
    }

    /// Claude Code covers its first row and a part of its last one once its text is scrolled away from its end, one picture
    /// after the text's first move, and uncovers them on the way back. They showed twice, in the middle of the text.
    func testWhatAProgramLaysOverItsTextStandsStillWhileTheTextGoesByUnderIt() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        let there: [(top: Int, overlaid: Bool, finger: Double)] = [
            (46, false, 2.5), (44, true, 1), (40, true, 3.3), (38, true, 2),
        ]
        let back: [(top: Int, overlaid: Bool, finger: Double)] = [
            (42, true, -1.5), (44, true, -2), (48, true, -2.5), (50, true, -1), (50, false, -0.4),
        ]
        for (step, picture) in (there + back).enumerated() {
            _ = view.move(by: picture.finger)
            let terminal = try self.picture(top: picture.top, overlaid: picture.overlaid)
            layer.contents = terminal
            for _ in 0 ..< 3 {
                // At the end where new text comes in, the first cover can't be told from text before the next picture.
                try assertOneText(
                    view, over: terminal, top: picture.top, overlaid: picture.overlaid, isPromptKnown: step != 1, "picture \(step)"
                )
                _ = view.move(by: picture.finger > 0 ? 0.3 : -0.3)
            }
        }
        view.cancel()
    }

    /// The same for a scroll that starts away from the end, where the program covers the rows from the first picture on.
    func testACoverThatIsThereFromTheStartStandsStill() throws {
        for way in [1, -1] {
            let layer = CALayer()
            layer.contents = try picture(top: 50, overlaid: true)
            let view = grabbed(layer)
            for step in 1 ... 4 {
                _ = view.move(by: Double(way) * 4.7)
                let terminal = try picture(top: 50 - 6 * way * step, overlaid: true)
                layer.contents = terminal
                try assertOneText(view, over: terminal, top: 50 - 6 * way * step, overlaid: true, "way \(way), picture \(step)")
            }
            view.cancel()
        }
    }

    /// Lines of the text are as blank as the row under it, which was taken for one of them. The button is a row further up
    /// then, and showed in the middle of the text wherever a blank line came by.
    func testBlankLinesDontTakeTheRowUnderTheTextAlong() throws {
        for start in 50 ..< 57 {
            for jumps in [[13, 4, 1, 6, -13, -4], [4, 2, 4, 2, -6, -4], [6, 6, 6, -4, -2, -6]] {
                let layer = CALayer()
                var top = start
                layer.contents = try picture(top: top, height: 30, overlaid: true, hasBlanks: true)
                let view = grabbed(layer)
                for jump in jumps {
                    _ = view.move(by: Double(jump) * 0.7)
                    top -= jump
                    let terminal = try picture(top: top, height: 30, overlaid: true, hasBlanks: true)
                    layer.contents = terminal
                    let name = "from \(start), \(jumps), at \(top)"
                    XCTAssertLessThanOrEqual(view.frame.maxY, 300, name)
                    try assertOneText(view, over: terminal, top: top, height: 30, overlaid: true, hasBlanks: true, name)
                }
                view.cancel()
            }
        }
    }

    /// A status line right under the text isn't text that something covers, however it changes with a scroll.
    func testAStatusLineUnderTheTextDoesntScroll() throws {
        let layer = CALayer()
        func withStatus(top: Int) throws -> IOSurface {
            let picture = try picture(top: top)
            for y in 20 * Self.cell ..< 21 * Self.cell {
                let line = (picture.baseAddress + y * picture.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                for x in 0 ..< 16 { line[x] = UInt32(8_000 + top) }
            }
            return picture
        }
        layer.contents = try withStatus(top: 50)
        let view = grabbed(layer)
        for top in [44, 38, 32] {
            _ = view.move(by: 5)
            layer.contents = try withStatus(top: top)
            XCTAssertEqual(view.frame, CGRect(x: 0, y: 0, width: 16, height: 200))
        }
        view.cancel()
    }

    /// The terminal may draw a jump over the picture on the screen before this view hears of it, so the text is covered from
    /// the touch on, by itself.
    func testTheTextIsCoveredBeforeTheFirstJump() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        XCTAssertEqual(view.frame, CGRect(x: 0, y: 0, width: 16, height: 220))
        XCTAssertEqual(try shown(by: view, on: 50), 0, accuracy: 0.001)
        // The finger is ahead of a program that hasn't answered.
        _ = view.move(by: 3, left: 30)
        XCTAssertEqual(try shown(by: view, on: 50), 0, accuracy: 0.001)
        view.cancel()
        XCTAssertTrue(view.isHidden)
    }

    /// A picture may be copied while the terminal draws the next one over it. The mixture fits nothing; the text goes on with
    /// the pictures after it. Another text that stays is taken up.
    func testAPictureHalfDrawnOverDoesntEndTheSliding() async throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50, height: 40)
        let view = grabbed(layer)
        _ = view.move(by: 0.5, left: 40)
        layer.contents = try picture(top: 37, height: 40)
        _ = view.move(by: 5, left: 35)
        let mixture = try picture(top: 33, height: 40)
        let other = try picture(top: 700, height: 40)
        for row in stride(from: 0, to: 40, by: 1) where row % 4 != 0 {
            let at = row * Self.cell * mixture.bytesPerRow
            (mixture.baseAddress + at).copyMemory(from: other.baseAddress + at, byteCount: Self.cell * mixture.bytesPerRow)
        }
        layer.contents = mixture
        XCTAssertFalse(view.isHidden, "the mixture ended the sliding")
        layer.contents = try picture(top: 32, height: 40)
        XCTAssertLessThan(try abs(shown(by: view, on: 32) - 5.5), 5.6, "it lost its place")
        XCTAssertGreaterThan(pictureFrames(of: view).count, 2, "it started over")

        layer.contents = other
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(pictureFrames(of: view).count, 1, "the other text wasn't taken up")
        view.cancel()
    }

    /// The first jump of a scroll may come after the finger has gone some rows: the text sets out from where it was.
    func testAFirstJumpThatComesLateDoesntShowAtOnce() throws {
        let layer = CALayer()
        layer.contents = try picture(top: 50)
        let view = grabbed(layer)
        XCTAssertEqual(view.move(by: 2.9), 1)
        layer.contents = try picture(top: 44)
        let newest = try XCTUnwrap(pictureFrames(of: view).last)
        // Six rows up shows the old text where it was; the finger is 2.9 rows further.
        XCTAssertLessThan(newest.minY, -50)
        view.cancel()
    }
}
