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
        let layer: CALayer
    }

    /// Sends the wheel reports that `move` and `land` had to leave for later, so the program doesn't take them for a
    /// faster wheel. Never called once the scroll has ended.
    var sendReports: ((Int) -> Void)?

    private var scroll = GhosttyStepScroll(rowsPerReport: rowsPerReport)
    private var pictures: [Picture] = []
    /// The rows that scroll, once a jump has shown them.
    private var region: Range<Int>?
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
        region = nil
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
            region = region.map { scrollingRows($0, after: shift) } ?? shift.region
            scroll.arrive(shift.rows, at: CACurrentMediaTime())
            add(copy, rows, at: scroll.arrived)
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
            pictures.removeLast().layer.removeFromSuperlayer()
            add(copy, rows, at: last.place)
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

    /// The rows that scroll, after one more move. A row at the edge that didn't go along isn't text: once its text leaves
    /// its end, Claude Code lays the last prompt over the top row and a button over the bottom one. Slid along with the
    /// text they would show up in the middle of it. A move that left out more than that had rows change on their own.
    private func scrollingRows(_ region: Range<Int>, after shift: GhosttyRowShift) -> Range<Int> {
        let moved = shift.region
        let top = moved.lowerBound - region.lowerBound <= Self.overlaidRows ? moved.lowerBound : region.lowerBound
        let bottom = region.upperBound - moved.upperBound <= Self.overlaidRows ? moved.upperBound : region.upperBound
        return top ..< bottom
    }

    /// Whether most of the rows that scroll hold something else now: new output, or another screen.
    private func isAnotherText(_ rows: [UInt64], than last: [UInt64]) -> Bool {
        guard let region else { return false }
        return region.filter { rows[$0] != last[$0] }.count * 2 > region.count
    }

    private func restart(with surface: IOSurfaceRef, _ rows: [UInt64]) {
        dropPictures()
        region = nil
        isHidden = true
        let isLanding = scroll.landing != nil
        scroll.restart()
        (late, lastWanted, lastAvailable, lastShown) = (0, 0, 0, 0)
        doubtedSince = nil
        if isLanding { return cancel() }
        add(surface, rows, at: 0)
    }

    private func dropPictures() {
        for picture in pictures { picture.layer.removeFromSuperlayer() }
        pictures = []
    }

    private func add(_ surface: IOSurfaceRef, _ rows: [UInt64], at place: Int) {
        let picture = CALayer()
        picture.contents = surface
        picture.contentsScale = displayScale
        picture.contentsGravity = .resize
        picture.isOpaque = true
        withoutAnimation { layer.addSublayer(picture) }
        pictures.append(Picture(surface: surface, rows: rows, place: place, layer: picture))
        if pictures.count > Self.keptPictures { pictures.remove(at: spare()).layer.removeFromSuperlayer() }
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
        let available = scroll.isPastEnd
            ? wanted
            : min(max(wanted, Double(places.min() ?? 0)), Double(places.max() ?? 0))
        // A jump that came late lets the text go further at once than the finger went: that is made up over a moment.
        late *= exp(-elapsed / (isCoasting ? Self.coastCatchUpTime : Self.catchUpTime))
        let gained = available - lastAvailable
        let ahead = gained - (wanted - lastWanted)
        if gained * ahead > 0 { late += abs(ahead) < abs(gained) ? ahead : gained }
        lastWanted = wanted
        lastAvailable = available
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
        let pixelHeight = CGFloat(IOSurfaceGetHeight(newest.surface))
        let part = CGRect(
            x: 0,
            y: CGFloat(region.lowerBound * cellPixels) / pixelHeight,
            width: 1,
            height: CGFloat(region.count * cellPixels) / pixelHeight
        )
        withoutAnimation {
            self.frame = CGRect(
                x: 0,
                y: CGFloat(region.lowerBound) * cell,
                width: CGFloat(IOSurfaceGetWidth(newest.surface)) / displayScale,
                height: CGFloat(region.count) * cell
            )
            for picture in pictures {
                picture.layer.contentsRect = part
                let offset = (shown - Double(picture.place)) * Double(cellPixels)
                picture.layer.frame = CGRect(
                    x: 0,
                    y: CGFloat(offset.rounded()) / displayScale,
                    width: bounds.width,
                    height: bounds.height
                )
            }
            isHidden = false
        }
        GhosttyRuntimeTrace.perf(
            "stepscroll.show at=\(String(format: "%.3f", shown)) wanted=\(String(format: "%.3f", wanted)) arrived=\(scroll.arrived)"
        )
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

    /// The hash of an empty row, taken as the one most rows share; nil when no two rows are alike.
    static func blank(in rows: [UInt64]) -> UInt64? {
        let counts = Dictionary(grouping: rows, by: { $0 }).mapValues(\.count)
        return counts.max { $0.value < $1.value }.flatMap { $0.value > 1 ? $0.key : nil }
    }
}
