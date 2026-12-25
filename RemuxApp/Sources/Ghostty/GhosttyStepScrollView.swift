import IOSurface
import QuartzCore
import UIKit

/// Shows a program's text moving with the finger while the program itself moves it several rows at a time.
///
/// It lies over the terminal's picture while a scroll lasts, and covers only the rows that scroll once a jump has shown
/// which. Until then it covers them all: the terminal draws several pictures of a jump faster than the screen shows them,
/// also over the one the screen is showing, and the jump would be seen by itself for a moment. Each picture
/// the terminal publishes is copied and compared row by row with the one before it. Pictures the program's jumps made
/// overlap in all but the rows that came in, so laid one after another they are the text the jumps passed over, and
/// this view shows the part of it `GhosttyStepScroll` says the finger is at. Once the text rests where the program has
/// it, the terminal's own picture shows the same, and the view goes away.
///
/// A program may lay something over the ends of its text once that is scrolled: Claude Code lays the last prompt over the
/// first row and a button over the middle of the last one. That stands still here while the text goes by under it.
@MainActor
final class GhosttyStepScrollView: UIView {
    /// The rows a program is taken to move for a wheel report.
    static let rowsPerReport = 6
    private static let keptPictures = 6
    /// How long the text goes on without a picture that can be laid beside the last one before it is given up.
    private static let doubtTime: TimeInterval = 0.1
    /// The most rows a program is taken to lay over either end of its text.
    private static let overlaidRows = 2
    /// How fast a wait for a late jump is made up, as a time constant: soon under a finger, evenly in a coast.
    private static let catchUpTime: Double = 0.1
    private static let coastCatchUpTime: Double = 0.25
    /// The time the text's speed is told from.
    private static let speedTime: TimeInterval = 0.015

    private struct Picture {
        let surface: IOSurfaceRef
        let rows: [UInt64]
        /// Where the program had its text in this picture (`GhosttyStepScroll.arrived`).
        var place: Int
        /// The rows at the ends of the text that have something else over them.
        var covers: [Int: Cover] = [:]
        /// All the rows that scroll, under every picture's text: what is beside a cover, for as long as no other picture
        /// has that text.
        let whole = CALayer()
        /// The rows that are text and nothing else.
        let text = CALayer()
    }

    /// What a program laid over a row of its text.
    private struct Cover: Equatable {
        /// The pixels across that it covers.
        let columns: Range<Int>
        /// Its background, nil when that is the text's own.
        let color: UInt32?
        /// Whether another picture showed the text that is under it.
        var isProven = true
    }

    /// Sends the wheel reports that `move` and `land` had to leave for later, so the program doesn't take them for a
    /// faster wheel. Never called once the scroll has ended.
    var sendReports: ((Int) -> Void)?

    private var scroll = GhosttyStepScroll(rowsPerReport: rowsPerReport)
    private var pictures: [Picture] = []
    /// The rows that scroll, covered ones included, once a jump has shown them.
    private var region: Range<Int>?
    /// What was last found over each row, to know it again in a picture no other one can be held against.
    private var knownCovers: [Int: Cover] = [:]
    private let wholes = CALayer()
    private let texts = CALayer()
    private let covers = CALayer()
    private var rendererLayer: CALayer?
    private var observation: NSKeyValueObservation?
    private var displayLink: CADisplayLink?
    private var cellPixels = 0
    private var displayScale: CGFloat = 1
    /// The rows the text shown is behind where it should be, after a jump came late.
    private var late: Double = 0
    private var lastWanted: Double = 0
    private var lastAvailable: Double = 0
    private var lastShown: Double = 0
    private var lastTick: TimeInterval = 0
    /// The speed of the text shown in rows a second, as it was before the last row that is here.
    private var speed: Double = 0
    private var speedFrom: (shown: Double, time: TimeInterval) = (0, 0)
    /// When the text shown was last a row or more from the end of the text that is here.
    private var nearedEndAt: TimeInterval = 0
    private var isCoasting = false
    /// Since when the terminal's pictures have nothing in common with the last one kept.
    private var doubtedSince: TimeInterval?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        isHidden = true
        for part in [wholes, texts, covers] {
            // A layer that isn't a view's own fades what is taken out of it.
            part.actions = ["sublayers": NSNull()]
            layer.addSublayer(part)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isActive: Bool { rendererLayer != nil }

    /// Whether the text still visibly moves to its rest, with no finger on it.
    var isComingToRest: Bool { isActive && scroll.isComingToRest(at: CACurrentMediaTime()) }

    /// Where the finger, and then its coast, has the text, in rows from where the scroll began.
    var finger: Double { scroll.finger }

    /// A finger starts to scroll the program `layer` shows; one that catches text still coming to rest goes on from
    /// where it is.
    func grab(layer: CALayer, cellPixels: Int, displayScale: CGFloat) {
        isCoasting = false
        if rendererLayer === layer, self.cellPixels == cellPixels, self.displayScale == displayScale {
            return holdShownText()
        }
        cancel()
        (speed, speedFrom) = (0, (0, 0))
        // A scroll whose view was cancelled may have gone on without it, and left its state.
        scroll.restart()
        guard cellPixels > 0 else { return }
        rendererLayer = layer
        self.cellPixels = cellPixels
        self.displayScale = max(displayScale, 1)
        lastTick = CACurrentMediaTime()
        takePicture()
        show()
        observation = layer.observe(\.contents, options: [.new]) { [weak self] _, _ in
            // GhosttyKit publishes on the main thread. Taken up in the same turn, the jump never shows by itself.
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { self?.takePicture() }
        }
    }

    /// The finger or its coast moved the text by `rows`, toward older content if positive; `left` is the way a coast still
    /// has to go. The result is the wheel reports to send now; the rest go through `sendReports`.
    func move(by rows: Double, left: Double? = nil) -> Int {
        isCoasting = left != nil
        let reports = scroll.move(by: rows, left: left, at: CACurrentMediaTime())
        show()
        ensureDisplayLink()
        return reports
    }

    func shouldLand(velocity: Double) -> Bool {
        scroll.shouldLand(velocity: velocity)
    }

    /// Whether a coast at `velocity` rows a second has got to the end of the program's text: the text goes past it and
    /// comes back by itself.
    func bounce(velocity: Double) -> Bool {
        guard speed != 0 else { return false }
        let now = CACurrentMediaTime()
        // The last row takes its time too.
        let stood = now - nearedEndAt - 1 / abs(speed)
        return scroll.bounce(velocity: velocity, shown: lastShown, speed: speed, stood: stood, at: now)
    }

    /// A finger holds the text where it is shown, which is behind where the coast had it while answers are late.
    private func holdShownText() {
        scroll.grab(shown: lastShown)
        (late, lastWanted, lastAvailable) = (0, lastShown, lastShown)
    }

    /// Stops text that is on its way to rest where it is, on the program's nearest stop.
    func stop() -> Int {
        guard !scroll.isPastEnd else { return 0 }
        holdShownText()
        return land(velocity: 0)
    }

    /// The finger let go, or its coast is ending at `velocity` rows a second; 0 also when a touch stopped the coast.
    func land(velocity: Double) -> Int {
        if velocity == 0, isCoasting, scroll.landing == nil { holdShownText() }
        let reports = scroll.land(velocity: velocity, at: CACurrentMediaTime())
        ensureDisplayLink()
        return reports
    }

    /// Ends the scroll at once, on the terminal's own picture.
    func cancel() {
        guard isActive else { return }
        GhosttyRuntimeTrace.perf("stepscroll.end arrived=\(scroll.arrived) requested=\(scroll.requested)")
        observation = nil
        displayLink?.invalidate()
        displayLink = nil
        rendererLayer = nil
        dropPictures()
        isHidden = true
        scroll.restart()
        (late, lastWanted, lastAvailable, lastShown) = (0, 0, 0, 0)
        doubtedSince = nil
    }

    // MARK: Pictures

    private func takePicture() {
        guard let rendererLayer, let source = GhosttyIOSurfaceFrame.iosurface(from: rendererLayer) else { return }
        let started = GhosttyRuntimeTrace.perfEnabled ? CACurrentMediaTime() : 0
        guard let copy = copy(of: source), let rows = GhosttyTerminalRowHashes.rows(of: copy, cellPixels: cellPixels)
        else { return cancel() }
        // The most a picture may move and still share half of its rows with the last one. In a pane too low for that the
        // text can't be followed anyway, and the program still has to get its reports.
        scroll.mostOutstanding = min(max(rows.count / 2, 2 * Self.rowsPerReport), GhosttyStepScroll.mostOutstanding)
        guard let last = pictures.last else { return add(copy, rows, at: scroll.arrived) }
        guard rows.count == last.rows.count, IOSurfaceGetWidth(copy) == IOSurfaceGetWidth(last.surface) else {
            // The terminal changed its size: what was here before it can't be laid beside it.
            restart(with: copy, rows)
            return
        }
        guard rows != last.rows else { return }

        let shift = GhosttyRowShift.find(
            from: last.rows,
            to: rows,
            expected: scroll.expected,
            blank: GhosttyTerminalRowHashes.blank(in: rows)
        )
        if let shift, continuesRegion(shift) {
            scroll.arrive(shift.rows, at: CACurrentMediaTime())
            add(copy, rows, at: scroll.arrived)
            region = scrollingRows(after: shift, from: last)
            findCovers()
            doubtedSince = nil
        } else if isAnotherText(rows, than: last.rows) {
            // When pictures come quickly the terminal may be drawing the next one over this one while it is copied. Such
            // a mixture fits nothing, but the picture after it does.
            let now = CACurrentMediaTime()
            guard let doubtedSince else {
                doubtedSince = now
                return
            }
            guard now - doubtedSince > Self.doubtTime else { return }
            restart(with: copy, rows)
        } else {
            doubtedSince = nil
            remove(at: pictures.count - 1)
            add(copy, rows, at: last.place)
            findCovers()
        }
        show()
        GhosttyRuntimeTrace.perf(
            "stepscroll.picture shift=\(shift?.rows ?? 0) region=\(region.map(String.init(describing:)) ?? "-") arrived=\(scroll.arrived) requested=\(scroll.requested) finger=\(String(format: "%.2f", scroll.finger)) took=\(String(format: "%.1f", (CACurrentMediaTime() - started) * 1_000))ms"
        )
    }

    /// A program may draw one jump in two pictures, the top rows first. The second one's move is a part of the first's.
    private func continuesRegion(_ shift: GhosttyRowShift) -> Bool {
        guard let region else { return true }
        return shift.region.clamped(to: region).count * 2 > region.count
    }

    /// The rows that scroll, after one more move from `last` to the newest picture. A row beside the moved ones that is
    /// covered in part is text too: what isn't covered goes along.
    private func scrollingRows(after shift: GhosttyRowShift, from last: Picture) -> Range<Int> {
        let newest = pictures[pictures.count - 1]
        let width = IOSurfaceGetWidth(newest.surface)
        func isCoveredInPart(_ row: Int) -> Bool {
            guard newest.rows.indices.contains(row), newest.rows[row] != last.rows[row] else { return false }
            let covers = [cover(on: row, of: newest, by: last), cover(on: row, of: last, by: newest)]
            return covers.contains { $0.map { $0.color != nil && $0.columns.count * 8 < width * 7 } ?? false }
        }
        // Blank rows under the text match blank lines in it, but stay where they are. So may a prompt over its first row.
        let moved = shift.region.filter { newest.rows[$0] != last.rows[$0] }
        var (top, bottom) = (moved.first ?? shift.region.lowerBound, moved.last.map { $0 + 1 } ?? shift.region.upperBound)
        if let region { (top, bottom) = (min(top, region.lowerBound), max(bottom, region.upperBound)) }
        // Blank lines may lie between the last row that changed and the covered one.
        top = (min(top, shift.region.lowerBound) - 1 ..< top).first(where: isCoveredInPart) ?? top
        bottom = (bottom ..< max(bottom, shift.region.upperBound) + 1).last(where: isCoveredInPart).map { $0 + 1 } ?? bottom
        return top ..< bottom
    }

    /// Tells the rows at the ends of the text that a program laid something over: another picture shows the same place of
    /// the text further in, and has something else there. At the end where the newest text comes in no picture does, and
    /// what was found there before is looked for.
    private func findCovers() {
        guard let region else { return }
        for index in pictures.indices {
            let picture = pictures[index]
            var found: [Int: Cover] = [:]
            for isTop in [true, false] {
                let further = pictures.filter { isTop ? $0.place > picture.place : $0.place < picture.place }
                let other = further.min { abs($0.place - picture.place) < abs($1.place - picture.place) }
                for depth in 0 ..< min(Self.overlaidRows, region.count) {
                    let row = isTop ? region.lowerBound + depth : region.upperBound - 1 - depth
                    if let cover = picture.covers[row], cover.isProven {
                        found[row] = cover
                    } else if let other, hasText(of: row, in: picture, other) {
                        guard let cover = cover(on: row, of: picture, by: other) else { continue }
                        (found[row], knownCovers[row]) = (cover, cover)
                    } else if let known = knownCovers[row], shows(known, on: row, of: picture) {
                        found[row] = known
                        found[row]?.isProven = false
                    }
                }
            }
            pictures[index].covers = found
        }
        showCovers()
    }

    /// Whether `other` shows the text of a row of `picture`, away from the end where something may be over it there.
    private func hasText(of row: Int, in picture: Picture, _ other: Picture) -> Bool {
        guard let region else { return false }
        let way = other.place - picture.place
        let end = way > 0 ? region.upperBound - Self.overlaidRows : region.lowerBound + Self.overlaidRows - 1
        return way > 0 ? row + way < end : row + way > end
    }

    /// What is over a row of `picture`, told from the same text in `other`; nil when nothing is.
    private func cover(on row: Int, of picture: Picture, by other: Picture) -> Cover? {
        let there = row + other.place - picture.place
        guard other.rows.indices.contains(there), picture.rows[row] != other.rows[there],
              let columns = GhosttyTerminalRowHashes.difference(
                  of: row, in: picture.surface, and: there, in: other.surface, cellPixels: cellPixels
              )
        else { return nil }
        let color = background(at: columns.lowerBound, on: row, of: picture)
        return Cover(columns: columns, color: color == background(at: columns.lowerBound, on: there, of: other) ? nil : color)
    }

    private func shows(_ cover: Cover, on row: Int, of picture: Picture) -> Bool {
        guard let color = cover.color else { return false }
        return background(at: cover.columns.lowerBound, on: row, of: picture) == color
            && background(at: cover.columns.upperBound - 1, on: row, of: picture) == color
    }

    /// Letters leave the first line of pixels of their row free.
    private func background(at column: Int, on row: Int, of picture: Picture) -> UInt32 {
        GhosttyTerminalRowHashes.pixel(column, line: row * cellPixels, of: picture.surface)
    }

    /// Whether most of the rows that scroll hold something else now: new output, or another screen.
    private func isAnotherText(_ rows: [UInt64], than last: [UInt64]) -> Bool {
        guard let region else { return false }
        return region.filter { rows[$0] != last[$0] }.count * 2 > region.count
    }

    private func restart(with surface: IOSurfaceRef, _ rows: [UInt64]) {
        dropPictures()
        isHidden = true
        let isLanding = scroll.landing != nil
        scroll.restart()
        (late, lastWanted, lastAvailable, lastShown) = (0, 0, 0, 0)
        doubtedSince = nil
        if isLanding { return cancel() }
        add(surface, rows, at: 0)
    }

    private func dropPictures() {
        while !pictures.isEmpty { remove(at: pictures.count - 1) }
        (region, knownCovers, covers.sublayers) = (nil, [:], nil)
    }

    private func remove(at index: Int) {
        let picture = pictures.remove(at: index)
        for part in [picture.whole, picture.text] { part.removeFromSuperlayer() }
    }

    private func add(_ surface: IOSurfaceRef, _ rows: [UInt64], at place: Int) {
        let picture = Picture(surface: surface, rows: rows, place: place)
        withoutAnimation {
            wholes.addSublayer(show(surface, in: picture.whole))
            texts.addSublayer(show(surface, in: picture.text))
        }
        pictures.append(picture)
        if pictures.count > Self.keptPictures { remove(at: spare()) }
    }

    @discardableResult
    private func show(_ surface: IOSurfaceRef, in layer: CALayer) -> CALayer {
        layer.contents = surface
        layer.contentsScale = displayScale
        layer.contentsGravity = .resize
        layer.isOpaque = true
        return layer
    }

    /// The picture the text shown needs least. What it has left behind goes first, but for the nearest, which still has
    /// some of it, and then what lies past the newest. Between those two the one goes whose neighbours are the closest,
    /// so the rest still overlap.
    private func spare() -> Int {
        let newest = pictures[pictures.count - 1].place
        let ahead = Double(newest) - lastShown
        let others = pictures.indices.dropLast()
        func distance(_ index: Int) -> Double { abs(Double(pictures[index].place) - lastShown) }
        let behind = others.filter { (Double(pictures[$0].place) - lastShown) * ahead <= 0 }
        if behind.count > 1, let furthest = behind.max(by: { distance($0) < distance($1) }) { return furthest }
        let places = pictures.map(\.place).sorted()
        func gap(without index: Int) -> Int {
            let place = pictures[index].place
            if Double(place - newest) * ahead >= 0 { return 0 }
            let at = places.firstIndex(of: place) ?? 0
            return at > 0 && at + 1 < places.count ? places[at + 1] - places[at - 1] : 0
        }
        return others.filter { !behind.contains($0) }.min { gap(without: $0) < gap(without: $1) } ?? 0
    }

    /// Metal draws over a picture it published once it has gone round its few frames, so keeping it takes a copy.
    private func copy(of source: IOSurfaceRef) -> IOSurfaceRef? {
        let bytesPerRow = IOSurfaceGetBytesPerRow(source)
        let height = IOSurfaceGetHeight(source)
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: IOSurfaceGetWidth(source),
            kIOSurfaceHeight: height,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfacePixelFormat: IOSurfaceGetPixelFormat(source),
        ]
        guard let copy = IOSurfaceCreate(properties as CFDictionary), IOSurfaceGetBytesPerRow(copy) == bytesPerRow,
              IOSurfaceLock(source, .readOnly, nil) == 0
        else { return nil }
        defer { IOSurfaceUnlock(source, .readOnly, nil) }
        guard IOSurfaceLock(copy, [], nil) == 0 else { return nil }
        defer { IOSurfaceUnlock(copy, [], nil) }
        IOSurfaceGetBaseAddress(copy).copyMemory(from: IOSurfaceGetBaseAddress(source), byteCount: bytesPerRow * height)
        if let colorSpace = IOSurfaceCopyValue(source, kIOSurfaceColorSpace) {
            IOSurfaceSetValue(copy, kIOSurfaceColorSpace, colorSpace)
        }
        return copy
    }

    // MARK: Showing

    private func show() {
        // Kept up before the first jump too, so one that comes late is made up for, and a program with nothing more to
        // show is given up on.
        let now = CACurrentMediaTime()
        let elapsed = now - lastTick
        lastTick = now

        let places = pictures.map(\.place)
        let wanted = scroll.position(at: now)
        let here = Double(places.min() ?? 0) ... Double(places.max() ?? 0)
        let available = scroll.isPastEnd ? wanted : min(max(wanted, here.lowerBound), here.upperBound)
        // A jump that came late lets the text go further at once than the finger went: that is made up over a moment.
        late *= exp(-elapsed / (isCoasting ? Self.coastCatchUpTime : Self.catchUpTime))
        let gained = available - lastAvailable
        let ahead = gained - (wanted - lastWanted)
        if gained * ahead > 0 { late += abs(ahead) < abs(gained) ? ahead : gained }
        lastWanted = wanted
        lastAvailable = available
        // A finger that turns round while the text is behind mustn't take it past the text that is here.
        if !scroll.isPastEnd { late = min(max(late, available - here.upperBound), available - here.lowerBound) }
        let shown = available - late
        lastShown = shown
        let isAtEnd = abs(shown - Double(scroll.arrived)) < 1
        if !isAtEnd { nearedEndAt = now }
        if now - speedFrom.time >= Self.speedTime {
            if !isAtEnd { speed = (shown - speedFrom.shown) / (now - speedFrom.time) }
            speedFrom = (shown, now)
        }

        guard let newest = pictures.last else { return }
        let region = region ?? 0 ..< newest.rows.count
        let cell = CGFloat(cellPixels) / displayScale
        withoutAnimation {
            self.frame = CGRect(
                x: 0,
                y: CGFloat(region.lowerBound) * cell,
                width: CGFloat(IOSurfaceGetWidth(newest.surface)) / displayScale,
                height: CGFloat(region.count) * cell
            )
            for part in [wholes, texts, covers] { part.position.y = -self.frame.minY }
            for picture in pictures {
                let offset = CGFloat(((shown - Double(picture.place)) * Double(cellPixels)).rounded()) / displayScale
                place(picture.whole, on: region, of: picture.surface, offset: offset)
                place(picture.text, on: text(in: region, of: picture), of: picture.surface, offset: offset)
            }
            isHidden = false
        }
        GhosttyRuntimeTrace.perf(
            "stepscroll.show at=\(String(format: "%.3f", shown)) wanted=\(String(format: "%.3f", wanted)) arrived=\(scroll.arrived)"
        )
    }

    /// The rows between those a program laid something over.
    private func text(in region: Range<Int>, of picture: Picture) -> Range<Int> {
        let ends = region.lowerBound + min(Self.overlaidRows, region.count / 2)
        let top = picture.covers.keys.filter { $0 < ends }.max().map { $0 + 1 } ?? region.lowerBound
        let bottom = picture.covers.keys.filter { $0 >= ends }.min() ?? region.upperBound
        return top ..< max(top, bottom)
    }

    /// Lays `rows` of a picture where they are in the terminal, moved down by `offset`.
    private func place(
        _ layer: CALayer, on rows: Range<Int>, _ columns: Range<Int>? = nil, of surface: IOSurfaceRef, offset: CGFloat = 0
    ) {
        let size = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
        let columns = columns ?? 0 ..< Int(size.width)
        let pixels = CGRect(
            x: columns.lowerBound, y: rows.lowerBound * cellPixels, width: columns.count, height: rows.count * cellPixels
        )
        layer.contentsRect = pixels.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
        layer.frame = pixels.applying(CGAffineTransform(scaleX: 1 / displayScale, y: 1 / displayScale))
            .offsetBy(dx: 0, dy: offset)
    }

    /// Lays what the program has over its text now where it has it.
    private func showCovers() {
        guard let newest = pictures.last else { return }
        withoutAnimation {
            covers.sublayers = newest.covers.map { row, cover in
                let layer = show(newest.surface, in: CALayer())
                place(layer, on: row ..< row + 1, cover.columns, of: newest.surface)
                return layer
            }
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func ensureDisplayLink() {
        guard isActive, displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc
    private func tick() {
        let now = CACurrentMediaTime()
        // No picture came after the one in doubt, so that one is what the terminal shows.
        if let doubtedSince, now - doubtedSince > Self.doubtTime { takePicture() }
        guard isActive else { return }
        show()
        let reports = scroll.send(at: now)
        if reports != 0 { sendReports?(reports) }
        guard doubtedSince == nil, scroll.isAtRest(at: now), abs(late) < 0.02 else { return }
        cancel()
    }
}

/// One hash for each row of cells of a terminal's picture, so rows can be told apart and found again elsewhere.
enum GhosttyTerminalRowHashes {
    /// Lines of pixels read in each row of cells: enough to tell any two texts apart, few enough to be quick.
    private static let linesPerRow = 6

    static func rows(of surface: IOSurfaceRef, cellPixels: Int) -> [UInt64]? {
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        guard cellPixels > 0, height >= cellPixels, bytesPerRow >= width * 4,
              IOSurfaceLock(surface, .readOnly, nil) == 0
        else { return nil }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let base = UnsafeRawPointer(IOSurfaceGetBaseAddress(surface))
        let words = width / 2
        return (0 ..< height / cellPixels).map { row in
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for line in 0 ..< linesPerRow {
                let y = row * cellPixels + (2 * line + 1) * cellPixels / (2 * linesPerRow)
                let pixels = (base + y * bytesPerRow).assumingMemoryBound(to: UInt64.self)
                for word in 0 ..< words {
                    hash = (hash ^ pixels[word]) &* 0x0000_0100_0000_01b3
                    hash ^= hash >> 29
                }
            }
            return hash
        }
    }

    /// The pixels across, from the first to the last, in which two rows of pictures of one size differ.
    static func difference(
        of row: Int, in surface: IOSurfaceRef, and other: Int, in otherSurface: IOSurfaceRef, cellPixels: Int
    ) -> Range<Int>? {
        guard IOSurfaceLock(surface, .readOnly, nil) == 0 else { return nil }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        guard IOSurfaceLock(otherSurface, .readOnly, nil) == 0 else { return nil }
        defer { IOSurfaceUnlock(otherSurface, .readOnly, nil) }
        let width = IOSurfaceGetWidth(surface)
        var (first, end) = (width, 0)
        for line in 0 ..< cellPixels {
            let mine = pixels(ofLine: row * cellPixels + line, in: surface)
            let others = pixels(ofLine: other * cellPixels + line, in: otherSurface)
            if let left = (0 ..< first).first(where: { mine[$0] != others[$0] }) { first = left }
            if let right = (end ..< width).last(where: { mine[$0] != others[$0] }) { end = right + 1 }
        }
        return first < end ? first ..< end : nil
    }

    static func pixel(_ column: Int, line: Int, of surface: IOSurfaceRef) -> UInt32 {
        guard IOSurfaceLock(surface, .readOnly, nil) == 0 else { return 0 }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        return pixels(ofLine: line, in: surface)[column]
    }

    private static func pixels(ofLine line: Int, in surface: IOSurfaceRef) -> UnsafePointer<UInt32> {
        (UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)) + line * IOSurfaceGetBytesPerRow(surface))
            .assumingMemoryBound(to: UInt32.self)
    }

    /// The hash of an empty row, taken as the one most rows share; nil when no two rows are alike.
    static func blank(in rows: [UInt64]) -> UInt64? {
        let counts = Dictionary(grouping: rows, by: { $0 }).mapValues(\.count)
        return counts.max { $0.value < $1.value }.flatMap { $0.value > 1 ? $0.key : nil }
    }
}
