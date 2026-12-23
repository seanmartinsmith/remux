import Foundation

/// A move of a block of rows between two pictures of a terminal: the block `region` holds the rows that moved and the
/// rows that came in, and everything outside it stood still.
struct GhosttyRowShift: Equatable {
    var region: Range<Int>
    /// How far the rows moved down the screen, toward older content; negative for up.
    var rows: Int

    /// Finds the move of up to `limit` rows (its sign is the direction) that explains `new` best, from one hash for each
    /// row of the two pictures. A program that scrolls keeps its input line and status in place and may change single
    /// rows as it moves the others, so the moved block is the run of rows with the most matches over mismatches. Of
    /// moves that match equally well, the one nearest `limit` is taken. Nil when nothing convincing moved.
    static func find(from old: [UInt64], to new: [UInt64], limit: Int, blank: UInt64?) -> GhosttyRowShift? {
        guard old.count == new.count, limit != 0, old != new else { return nil }
        let count = old.count
        let direction = limit > 0 ? 1 : -1
        var best: (score: Double, shift: GhosttyRowShift)?
        for distance in stride(from: min(abs(limit), count - 2), through: 1, by: -1) {
            let shift = distance * direction
            guard let run = bestRun(from: old, to: new, shift: shift, blank: blank) else { continue }
            if best.map({ run.score > $0.score }) ?? true {
                let region = min(run.rows.lowerBound, run.rows.lowerBound + shift)
                    ..< max(run.rows.upperBound, run.rows.upperBound + shift)
                best = (run.score, GhosttyRowShift(region: region, rows: shift))
            }
        }
        return best?.shift
    }

    /// The run of old rows that are most convincingly `shift` rows further on in `new`: a match of a row with
    /// something on it counts one, a mismatch takes one off, a blank row on a blank row barely counts.
    private static func bestRun(
        from old: [UInt64],
        to new: [UInt64],
        shift: Int,
        blank: UInt64?
    ) -> (score: Double, rows: Range<Int>)? {
        let candidates = max(0, -shift) ..< min(old.count, old.count - shift)
        var best: (score: Double, rows: Range<Int>, matches: Int)?
        var start = candidates.lowerBound
        var score = 0.0
        var matches = 0
        for row in candidates {
            if score <= 0 {
                start = row
                score = 0
                matches = 0
            }
            if old[row] == new[row + shift] {
                let isBlank = old[row] == blank
                score += isBlank ? 0.01 : 1
                matches += isBlank ? 0 : 1
            } else {
                score -= 1
            }
            if score > best?.score ?? 0 { best = (score, start ..< row + 1, matches) }
        }
        guard let best, best.matches >= 3 else { return nil }
        return (best.score, best.rows)
    }
}

/// Where the text is while a finger scrolls a program that moves several rows for each wheel report.
///
/// The program can only jump. Reports therefore go out ahead of the finger, so the rows a jump brings in are already
/// here when the finger gets to them, and the screen shows the text where the finger has it, between the jumps. All
/// positions are in rows, growing toward older content.
struct GhosttyStepScroll {
    /// The rows the program moves for a report.
    let rowsPerReport: Int
    /// How far ahead of the finger the reports stay, in rows: the time a jump takes to get here, at the finger's speed.
    static let lead: Double = 3
    /// The travel against the last direction that counts as a turn, so a resting finger's tremble sends nothing.
    static let turn: Double = 1
    /// A program that hasn't moved this long after a report has nothing more to show in that direction.
    static let patience: TimeInterval = 0.4
    /// Programs take a wheel that turns for one that bounced, and pass over the first report the other way when it comes
    /// this soon after the last one (measured with Claude Code). A turn within that time gets one report more.
    static let bounceTime: TimeInterval = 1.5
    /// The time constant UIKit's own coast slows down with: the speed times this is the way left.
    static let coastTime: Double = 0.5
    /// A coast is brought to rest on one of the program's stops once this few rows are left.
    static let landingRows: Double = 8
    private static let restingTime: Double = 0.07
    private static let shortestLanding: Double = 0.15
    private static let longestLanding: Double = 0.6

    /// Where the finger, and then the coast, has the text.
    private(set) var finger: Double = 0
    /// Where the program was asked to be.
    private(set) var requested: Int = 0
    /// Where the program's last picture is.
    private(set) var arrived: Int = 0
    /// The rows moved to rest after the finger let go; nil while it leads.
    private(set) var landing: Landing?
    private var direction: Double = 0
    private var turnedAt: Double = 0
    private var waitingSince: TimeInterval?
    private var lastReport: (direction: Int, time: TimeInterval)?
    /// The rows a turn's extra report moves a program that didn't pass one over.
    private var spare = 0

    struct Landing: Equatable {
        let from: Double
        let to: Int
        let start: TimeInterval
        /// How long the way left takes to shrink to a third.
        let time: Double
        /// Whether it starts from rest, not from the coast's speed.
        let fromRest: Bool

        func position(at now: TimeInterval) -> Double {
            let elapsed = max(0, now - start) / time
            let left = exp(-elapsed) * (fromRest ? 1 + elapsed : 1)
            return Double(to) - (Double(to) - from) * left
        }
    }

    init(rowsPerReport: Int) {
        self.rowsPerReport = max(rowsPerReport, 1)
    }

    /// The reports still on their way, in rows.
    var outstanding: Int { requested - arrived }

    /// How far the program's next picture may have moved.
    var reach: Int { outstanding * spare < 0 ? outstanding : outstanding + spare }

    /// A finger came down where the text is now.
    mutating func grab(at now: TimeInterval) {
        if let landing { finger = landing.position(at: now) }
        landing = nil
        direction = 0
        turnedAt = finger
    }

    /// The finger or its coast moved by `rows`. The result is the reports to send, negative toward newer content.
    mutating func move(by rows: Double, at now: TimeInterval) -> Int {
        guard rows != 0 else { return 0 }
        giveUpWaiting(at: now)
        finger += rows
        let heading: Double = rows > 0 ? 1 : -1
        if direction == 0 {
            direction = heading
            turnedAt = finger
        } else if heading == direction {
            turnedAt = direction > 0 ? max(turnedAt, finger) : min(turnedAt, finger)
        }
        if (finger - turnedAt) * direction <= -Self.turn {
            direction = -direction
            turnedAt = finger
        }
        let short = (finger + direction * Self.lead - Double(requested)) * direction
        guard short > 0 else { return 0 }
        return ask(Int((short / Double(rowsPerReport)).rounded(.up)) * Int(direction), at: now)
    }

    /// Whether a coast at `velocity` rows a second is near enough its end to be landed on one of the program's stops.
    func shouldLand(velocity: Double) -> Bool {
        abs(velocity) * Self.coastTime <= Self.landingRows
    }

    /// The finger let go, or its coast is ending: the text goes on to the program's stop nearest to where it would have
    /// come to rest. The result is the reports that takes.
    mutating func land(velocity: Double, at now: TimeInterval) -> Int {
        guard landing == nil else { return 0 }
        giveUpWaiting(at: now)
        // Too slow to carry a row is a finger that stopped.
        let velocity = abs(velocity) * Self.coastTime < 1 ? 0 : velocity
        let step = Double(rowsPerReport)
        let rest = finger + velocity * Self.coastTime
        var stop = Double(requested) + ((rest - Double(requested)) / step).rounded() * step
        // A coast never turns back to land.
        if velocity != 0, (stop - finger) * velocity <= 0 { stop += velocity > 0 ? step : -step }
        let left = abs(stop - finger)
        let time = velocity == 0
            ? Self.restingTime
            : min(max(left / abs(velocity), Self.shortestLanding), Self.longestLanding)
        let reports = ask(Int(((stop - Double(requested)) / step).rounded()), at: now)
        landing = Landing(from: finger, to: requested, start: now, time: time, fromRest: velocity == 0)
        return reports
    }

    /// The program's picture moved by `rows`.
    mutating func arrive(_ rows: Int, at now: TimeInterval) {
        arrived += rows
        let beyond = arrived - requested
        if beyond * spare > 0 {
            // It took every report of a turn, so it is further than asked, and the text goes along.
            spare -= beyond
            requested = arrived
            if let landing { rest(from: landing.position(at: now), at: now) }
        }
        waitingSince = outstanding == 0 ? nil : now
    }

    /// The picture changed in a way no move explains: the text is where the picture has it.
    mutating func restart() {
        let lastReport = lastReport
        self = GhosttyStepScroll(rowsPerReport: rowsPerReport)
        self.lastReport = lastReport
    }

    /// Where the text should be shown at `now`.
    mutating func position(at now: TimeInterval) -> Double {
        giveUpWaiting(at: now)
        return landing?.position(at: now) ?? finger
    }

    /// Whether the text has come to rest where the program's picture has it.
    func isAtRest(at now: TimeInterval) -> Bool {
        guard let landing, outstanding == 0 else { return false }
        return abs(landing.position(at: now) - Double(arrived)) < 0.02
    }

    private mutating func ask(_ reports: Int, at now: TimeInterval) -> Int {
        guard reports != 0 else { return 0 }
        requested += reports * rowsPerReport
        waitingSince = outstanding == 0 ? nil : now
        let direction = reports.signum()
        let turns = lastReport.map { $0.direction != direction && now - $0.time < Self.bounceTime } ?? false
        lastReport = (direction, now)
        if turns {
            spare = direction * rowsPerReport
        } else if spare.signum() != direction {
            spare = 0
        }
        return turns ? reports + direction : reports
    }

    /// Brings the text from `position` to where the program is.
    private mutating func rest(from position: Double, at now: TimeInterval) {
        landing = Landing(from: position, to: arrived, start: now, time: Self.restingTime, fromRest: true)
    }

    /// The program stopped short of what was asked, at an end of its text: that is as far as the text goes.
    private mutating func giveUpWaiting(at now: TimeInterval) {
        guard let waitingSince, now - waitingSince > Self.patience else { return }
        self.waitingSince = nil
        let position = landing?.position(at: now) ?? finger
        let end = Double(arrived)
        let overshot = outstanding > 0 ? position > end : position < end
        requested = arrived
        spare = 0
        if landing != nil { rest(from: position, at: now) }
        if overshot || landing != nil {
            finger = landing == nil ? end : position
            turnedAt = finger
        }
    }
}
