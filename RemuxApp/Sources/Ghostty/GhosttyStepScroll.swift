import Foundation

/// A move of a block of rows between two pictures of a terminal: the block `region` holds the rows that moved and the
/// rows that came in, and everything outside it stood still.
struct GhosttyRowShift: Equatable {
    var region: Range<Int>
    /// How far the rows moved down the screen, toward older content; negative for up.
    var rows: Int

    /// Finds the move that explains `new` best, from one hash for each row of the two pictures. A program that scrolls
    /// keeps its input line and status in place and may change single rows as it moves the others, so the moved block is
    /// the run of rows with the most matches over mismatches. Nil when nothing convincing moved, or standing still
    /// explains as many rows, as among rows that are all alike.
    ///
    /// `expected` is the move the reports still on their way add up to. The picture may show another: the answer to a
    /// report that a later one takes back, or a jump the program made longer. Such a move counts too when most of the
    /// text took part in it. Of moves that match equally well, the one nearest `expected` is taken.
    static func find(from old: [UInt64], to new: [UInt64], expected: Int, blank: UInt64?) -> GhosttyRowShift? {
        guard old.count == new.count, old.count > 2, old != new else { return nil }
        let most = old.count - 2
        var best: (score: Double, shift: GhosttyRowShift)?
        for shift in -most ... most where shift != 0 {
            guard let run = bestRun(from: old, to: new, shift: shift, blank: blank) else { continue }
            let isExpected = shift * expected > 0 && abs(shift) <= abs(expected)
            guard isExpected || run.isMostOfTheText else { continue }
            if let best {
                guard run.score > best.score
                    || (run.score == best.score && abs(shift - expected) < abs(best.shift.rows - expected))
                else { continue }
            }
            let region = min(run.rows.lowerBound, run.rows.lowerBound + shift)
                ..< max(run.rows.upperBound, run.rows.upperBound + shift)
            guard run.matches > region.count(where: { old[$0] == new[$0] && old[$0] != blank }) else { continue }
            best = (run.score, GhosttyRowShift(region: region, rows: shift))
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
    ) -> (score: Double, rows: Range<Int>, matches: Int, isMostOfTheText: Bool)? {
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
        let text = candidates.count { old[$0] != blank }
        return (best.score, best.rows, best.matches, best.matches * 2 > text)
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
    /// How far ahead of the finger the reports stay at least, in rows.
    static let lead: Double = 3
    /// How much longer than usual an answer may take before a moving finger gets to the end of the text that is here.
    static let answerSlack: TimeInterval = 0.05
    /// How far ahead of the program's last picture it is asked to be at most, in rows. After a stall on the way all of it
    /// comes in one picture, and that has to share enough rows with the last one to be recognized.
    static let mostOutstanding = 18
    /// The same for a screen as small as this one, where fewer rows are there to be shared.
    var mostOutstanding = Self.mostOutstanding
    /// The travel against the last direction that counts as a turn, so a resting finger's tremble sends nothing.
    static let turn: Double = 1
    /// A program that hasn't moved this long after a report has nothing more to show in that direction.
    static let patience: TimeInterval = 0.4
    /// How long after the last report a picture that answers one may still come, so the text isn't taken to be at rest.
    static let answerTime: TimeInterval = 1
    /// Programs take a wheel that turns for one that bounced, and pass over the first report the other way when it comes
    /// this soon after the last one (measured with Claude Code). A turn within that time gets one report more.
    static let bounceTime: TimeInterval = 1.5
    /// The shortest time between two bursts of reports the same way. Reports that come quicker count as a faster wheel,
    /// and the program moves more rows for each: Claude Code within 40 ms, more so with every one that follows. The text
    /// then gets further than asked, in jumps that share too few rows with the last picture to be recognized.
    static let pace: TimeInterval = 0.05
    /// The reports that stay exact however quickly they follow each other (measured).
    static let burst = 4
    /// How long a burst may be added to: a flick's speed shows only after its first report.
    static let burstTime: TimeInterval = 0.025
    /// The time constant UIKit's own coast slows down with: the speed times this is the way left.
    static let coastTime: Double = 0.5
    /// How long a coast goes on without an answer before it gets to the end of the text that is here.
    static let coastSlack: TimeInterval = 0.1
    /// A coast is brought to rest on one of the program's stops once this few rows are left.
    static let landingRows: Double = 8
    /// A program that has nothing more to show for this long after it answered a report with fewer rows than the report is
    /// worth is at the end of its text.
    static let endTime: TimeInterval = 0.06
    /// The same for one that hasn't answered the last reports at all, which may only be late. A coast is asked for so far
    /// ahead that its text mostly lasts as long.
    static let silentEndTime: TimeInterval = 0.15
    /// Three pictures of a phone's screen.
    static let longestStand: TimeInterval = 0.05
    /// A link that carried nothing for this long may be asleep, as a phone's Wi-Fi is, and is late to wake up: what isn't
    /// answered then says nothing about the text.
    static let awakeTime: TimeInterval = 0.15
    /// The time constant of the spring that takes a coast past the end and back, as in a scroll view: furthest after this
    /// long, by the speed times this over e.
    private static let bounceBackTime: Double = 0.1
    private static let restingTime: Double = 0.07
    private static let shortestLanding: Double = 0.15
    private static let longestLanding: Double = 0.6

    /// Where the finger, and then the coast, has the text.
    private(set) var finger: Double = 0
    /// Where the program was asked to be.
    private(set) var requested: Int = 0
    /// Where the program is to be asked to be, once the reports left to send have gone out at their pace.
    private(set) var goal: Int = 0
    /// Where the program's last picture is.
    private(set) var arrived: Int = 0
    /// The rows moved to rest after the finger let go; nil while it leads.
    private(set) var landing: Landing?
    private var direction: Double = 0
    private var turnedAt: Double = 0
    private var waitingSince: TimeInterval?
    private var lastReport: (direction: Int, time: TimeInterval)?
    /// The reports sent the same way without a pause between them.
    private var burst: (reports: Int, start: TimeInterval) = (0, 0)
    /// The finger's speed in rows a second, smoothed.
    private var speed: Double = 0
    private var movedAt: TimeInterval?
    /// How long a jump takes to get here after it was asked for, smoothed.
    private var delay: TimeInterval = 0
    /// Where each report on its way takes the program, and when it was sent.
    private var asked: [(place: Int, time: TimeInterval)] = []
    /// The speed of the coast that met the end of the text, in rows a second.
    private var coastAtEnd: Double = 0
    /// When the program's last picture came.
    private var arrivedAt: TimeInterval = -.infinity
    /// The rows a turn's extra report moves a program that didn't pass one over.
    private var spare = 0
    /// Where the program was asked to be before the last turn, until a picture shows that it has turned: it may still get
    /// there first, and all of the way back from there may come in one picture.
    private var turnedFrom: Int?

    struct Landing: Equatable {
        let from: Double
        let to: Int
        let start: TimeInterval
        /// How long the way left takes to shrink to a third.
        let time: Double
        /// Whether it starts from rest, not from the coast's speed.
        let fromRest: Bool
        /// Whether the text goes along with the program, not on from a finger or its coast.
        var isProgramsOwn = false
        /// The speed in rows a second the text met its end with, to go past it and come back; 0 but for that.
        var pastEnd: Double = 0

        func position(at now: TimeInterval) -> Double {
            let elapsed = max(0, now - start) / time
            let left = exp(-elapsed) * (fromRest ? 1 + elapsed : 1)
            return Double(to) - (Double(to) - from) * left + pastEnd * time * elapsed * exp(-elapsed)
        }
    }

    init(rowsPerReport: Int) {
        self.rowsPerReport = max(rowsPerReport, 1)
    }

    /// The reports still on their way, in rows.
    var outstanding: Int { requested - arrived }

    /// Whether reports are left to send.
    var isShortOfGoal: Bool { abs(goal - requested) >= rowsPerReport }

    /// The move the program's next pictures are expected to make in all.
    var expected: Int { outstanding * spare < 0 ? outstanding : outstanding + spare }

    /// A finger came down on the text `shown`.
    mutating func grab(shown: Double) {
        finger = shown
        landing = nil
        goal = requested
        direction = 0
        turnedAt = finger
        (speed, movedAt) = (0, nil)
    }

    /// The finger or its coast moved by `rows`; `left` is the way a coast still has to go, nil while the finger leads.
    /// The result is the reports to send now, negative toward newer content; `send` gives the rest of them later.
    mutating func move(by rows: Double, left: Double? = nil, at now: TimeInterval) -> Int {
        if let left { return coast(by: rows, left: left, at: now) }
        guard rows != 0 else { return 0 }
        giveUpWaiting(at: now)
        finger += rows
        if let movedAt, now > movedAt {
            // Two movements may be told of right after each other; the finger took a frame for each.
            let latest = abs(rows) / max(now - movedAt, 1.0 / 120)
            speed = speed == 0 ? latest : speed * 0.7 + latest * 0.3
        }
        movedAt = now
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
        // A jump asked for now gets here when the finger is this much further, and the next one can't be asked for sooner
        // than the pace allows.
        let lead = max(Self.lead, speed * (delay + Self.pace + Self.answerSlack))
        goal = requested + reports(toCover: finger + direction * lead, heading: direction) * rowsPerReport
        return send(at: now)
    }

    /// Where a coast ends is known from its start, so the program is asked for no more than the way there: reports taken
    /// back make it pass over the next ones, or jump further than asked. It is asked as far ahead as the coast gets while
    /// an answer is late, and not for all of the way at once, because a finger that stops the coast, or turns it round,
    /// needs the program back where the text is.
    private mutating func coast(by rows: Double, left: Double, at now: TimeInterval) -> Int {
        giveUpWaiting(at: now)
        finger += rows
        turnedAt = finger
        let end = stop(at: finger + left, coasting: left)
        let heading: Double = left < 0 ? -1 : 1
        let ahead = max(Self.landingRows, abs(left) / Self.coastTime * (delay + Self.pace + Self.coastSlack))
        let soon = requested + reports(toCover: finger + heading * ahead, heading: heading) * rowsPerReport
        goal = Double(end - soon) * heading > 0 ? soon : end
        return send(at: now)
    }

    /// The reports it takes from where the program was asked to be until it covers `place`: none when it does.
    private func reports(toCover place: Double, heading: Double) -> Int {
        let short = (place - Double(requested)) * heading
        return short > 0 ? Int((short / Double(rowsPerReport)).rounded(.up)) * Int(heading) : 0
    }

    /// The reports to send now of those that are left, negative toward newer content.
    mutating func send(at now: TimeInterval) -> Int {
        let left = (goal - requested) / rowsPerReport, direction = left.signum()
        guard left != 0 else { return 0 }
        if let lastReport, lastReport.direction == direction, now - lastReport.time < Self.pace {
            if now - burst.start > Self.burstTime { return 0 }
        } else {
            burst = (0, now)
        }
        let reports = ask(min(abs(left), Self.burst - burst.reports) * direction, at: now)
        burst.reports += abs(reports)
        return reports
    }

    /// The program's stop nearest to `rest`. A coast, with `coasting` rows to go, never turns back for it, and goes on to
    /// what was asked for already when that is less than a report further.
    private func stop(at rest: Double, coasting: Double) -> Int {
        let ahead = Double(requested) - rest
        if ahead * coasting > 0, abs(ahead) < Double(rowsPerReport) { return requested }
        let stop = requested - Int((ahead / Double(rowsPerReport)).rounded()) * rowsPerReport
        guard coasting != 0, (Double(stop) - finger) * coasting <= 0 else { return stop }
        return stop + (coasting > 0 ? rowsPerReport : -rowsPerReport)
    }

    /// Whether a coast at `velocity` rows a second is near enough its end to be landed on one of the program's stops.
    func shouldLand(velocity: Double) -> Bool {
        abs(velocity) * Self.coastTime <= Self.landingRows
    }

    /// Whether the text goes past the program's end, or comes back from there.
    var isPastEnd: Bool { landing.map { $0.pastEnd != 0 } ?? false }

    /// Lets a coast at `velocity` rows a second go past the end of the program's text and come back, once the text
    /// `shown` has got there. False when it hasn't. It goes past at the `speed` it came with, which is less than the
    /// coast's while the text catches up with a late jump. Text that has `stood` there too long to seem in motion stays.
    mutating func bounce(
        velocity: Double, shown: Double, speed: Double, stood: TimeInterval, at now: TimeInterval
    ) -> Bool {
        guard stood < Self.longestStand, landing == nil, let first = asked.first, Double(outstanding) * velocity > 0,
              (finger - Double(arrived)) * velocity >= 0, abs(shown - Double(arrived)) < 1, speed * velocity > 0,
              first.time - arrivedAt < Self.awakeTime,
              now - max(first.time, arrivedAt) >= max(
                  (first.place - arrived) % rowsPerReport == 0 ? Self.silentEndTime : Self.endTime, delay * 1.5
              )
        else { return false }
        goal = requested
        coastAtEnd = velocity
        landing = Landing(
            from: Double(arrived), to: arrived, start: now, time: Self.bounceBackTime, fromRest: true,
            pastEnd: abs(speed) < abs(velocity) ? speed : velocity
        )
        return true
    }

    /// The finger let go, or its coast is ending: the text goes on to the program's stop nearest to where it would have
    /// come to rest. The result is the reports that takes.
    mutating func land(velocity: Double, at now: TimeInterval) -> Int {
        guard landing == nil else { return 0 }
        giveUpWaiting(at: now)
        // Too slow to carry a row is a finger that stopped.
        let velocity = abs(velocity) * Self.coastTime < 1 ? 0 : velocity
        let left = velocity * Self.coastTime
        let stop = stop(at: finger + left, coasting: left)
        let way = abs(Double(stop) - finger)
        let time = velocity == 0
            ? Self.restingTime
            : min(max(way / abs(velocity), Self.shortestLanding), Self.longestLanding)
        goal = stop
        landing = Landing(from: finger, to: stop, start: now, time: time, fromRest: velocity == 0)
        return send(at: now)
    }

    /// The program's picture moved by `rows`.
    mutating func arrive(_ rows: Int, at now: TimeInterval) {
        let wasOutstanding = outstanding
        if isPastEnd { goOn(at: now) }
        arrived += rows
        arrivedAt = now
        if outstanding == 0 || rows.signum() == lastReport?.direction { turnedFrom = nil }
        while let first = asked.first, (arrived - first.place) * rows >= 0 {
            asked.removeFirst()
            delay = delay == 0 ? now - first.time : delay * 0.5 + (now - first.time) * 0.5
        }
        let beyond = arrived - requested
        let tookATurnsSpare = beyond * spare > 0
        // Programs make their jumps longer when reports come fast.
        let jumpedFurther = wasOutstanding * rows > 0 && beyond * rows > 0
        // Nothing asked for this: the program moves its text itself, as with new output.
        let movedByItself = lastReport.map { now - $0.time > Self.patience } ?? true
        if tookATurnsSpare || jumpedFurther || movedByItself {
            // The program is further than asked, and the text goes along, but for what is left to ask for.
            spare = tookATurnsSpare ? spare - beyond : 0
            let left = movedByItself ? 0 : goal - arrived
            requested = arrived
            goal = left * rows > 0 ? arrived + left / rowsPerReport * rowsPerReport : arrived
            if let landing { rest(from: landing.position(at: now), at: now) }
        }
        waitingSince = outstanding == 0 ? nil : now
    }

    /// The picture changed in a way no move explains: the text is where the picture has it.
    mutating func restart() {
        let (lastReport, burst, delay, mostOutstanding) = (lastReport, burst, delay, mostOutstanding)
        self = GhosttyStepScroll(rowsPerReport: rowsPerReport)
        (self.lastReport, self.burst, self.delay, self.mostOutstanding) = (lastReport, burst, delay, mostOutstanding)
    }

    /// Where the text should be shown at `now`.
    mutating func position(at now: TimeInterval) -> Double {
        giveUpWaiting(at: now)
        return landing?.position(at: now) ?? finger
    }

    /// Whether the text is on its way to rest from a finger or its coast, and more than half a row from it. Text that goes
    /// along with a program's output isn't: a touch on that is meant for it.
    func isComingToRest(at now: TimeInterval) -> Bool {
        landing.map { !$0.isProgramsOwn && abs($0.position(at: now) - Double($0.to)) > 0.5 } ?? false
    }

    /// Whether the text has come to rest where the program's picture has it, and no answer to a report is to come.
    func isAtRest(at now: TimeInterval) -> Bool {
        guard let landing, outstanding == 0, !isShortOfGoal else { return false }
        if let lastReport, now - lastReport.time < Self.answerTime { return false }
        return abs(landing.position(at: now) - Double(arrived)) < 0.02
    }

    private mutating func ask(_ reports: Int, at now: TimeInterval) -> Int {
        let direction = reports.signum()
        if let lastReport, lastReport.direction == -direction, outstanding != 0 { turnedFrom = requested }
        let from = turnedFrom.map { direction > 0 ? min($0, arrived) : max($0, arrived) } ?? arrived
        let room = max(mostOutstanding - (requested - from) * direction, 0) / rowsPerReport
        let reports = min(abs(reports), room) * direction
        guard reports != 0 else { return 0 }
        requested += reports * rowsPerReport
        // A turn asked back to where the program is still waits for a picture that shows it.
        waitingSince = outstanding == 0 && turnedFrom == nil ? nil : now
        if lastReport?.direction != direction { asked = [] }
        asked.append((requested, now))
        let turns = lastReport.map { $0.direction != direction && now - $0.time < Self.bounceTime } ?? false
        lastReport = (direction, now)
        if turns {
            spare = direction * rowsPerReport
        } else if spare.signum() != direction {
            spare = 0
        }
        return turns ? reports + direction : reports
    }

    /// The answer was only late and there is more text: it goes on as its coast would have by itself.
    private mutating func goOn(at now: TimeInterval) {
        guard let landing else { return }
        let position = landing.position(at: now)
        let left = coastAtEnd * Self.coastTime * exp(-(now - landing.start) / Self.coastTime)
        goal = stop(at: position + left, coasting: left)
        self.landing = Landing(from: position, to: goal, start: now, time: Self.coastTime, fromRest: false)
    }

    /// Brings the text from `position` to where the program is, or will be with the reports that are left.
    private mutating func rest(from position: Double, at now: TimeInterval) {
        landing = Landing(
            from: position, to: goal, start: now, time: Self.restingTime, fromRest: true, isProgramsOwn: true
        )
    }

    /// The program is done, somewhere else than asked. Short of it is an end of its text: that is as far as the text goes.
    private mutating func giveUpWaiting(at now: TimeInterval) {
        guard let waitingSince, now - waitingSince > Self.patience else { return }
        self.waitingSince = nil
        let position = landing?.position(at: now) ?? finger
        let end = Double(arrived)
        let isShort = lastReport.map { $0.direction * outstanding > 0 } ?? false
        let overshot = isShort && (outstanding > 0 ? position > end : position < end)
        requested = arrived
        goal = arrived
        (spare, turnedFrom) = (0, nil)
        if landing != nil, !isPastEnd { rest(from: position, at: now) }
        if overshot || landing != nil {
            finger = landing == nil ? end : position
            turnedAt = finger
        }
    }
}
