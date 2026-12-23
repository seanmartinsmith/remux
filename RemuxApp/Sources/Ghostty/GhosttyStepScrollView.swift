import IOSurface
import QuartzCore
import UIKit

/// Shows a program's text moving with the finger while the program itself moves it several rows at a time.
///
/// It lies over the terminal's picture and covers only the rows that scroll, and only while a scroll lasts. Each picture
/// the terminal publishes is copied and compared row by row with the one before it. Pictures the program's jumps made
/// overlap in all but the rows that came in, so laid one after another they are the text the jumps passed over, and
/// this view shows the part of it `GhosttyStepScroll` says the finger is at. Once the text rests where the program has
/// it, the terminal's own picture shows the same, and the view goes away.
@MainActor
final class GhosttyStepScrollView: UIView {
    /// The rows a program is taken to move for a wheel report.
    static let rowsPerReport = 6
    private static let keptPictures = 6
    /// How fast a wait for a late jump is made up, as a time constant.
    private static let catchUpTime: Double = 0.1

    private struct Picture {
        let surface: IOSurfaceRef
        let rows: [UInt64]
        /// Where the program had its text in this picture (`GhosttyStepScroll.arrived`).
        var place: Int
        let layer: CALayer
    }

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
    private var lastTick: TimeInterval = 0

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

    /// A finger starts to scroll the program `layer` shows; one that catches text still coming to rest goes on from
    /// where it is.
    func grab(layer: CALayer, cellPixels: Int, displayScale: CGFloat) {
        if rendererLayer === layer, self.cellPixels == cellPixels, self.displayScale == displayScale {
            return scroll.grab(at: CACurrentMediaTime())
        }
        cancel()
        // A scroll whose view was cancelled may have gone on without it, and left its state.
        scroll.restart()
        guard cellPixels > 0 else { return }
        rendererLayer = layer
        self.cellPixels = cellPixels
        self.displayScale = max(displayScale, 1)
        lastTick = CACurrentMediaTime()
        takePicture()
        observation = layer.observe(\.contents, options: [.new]) { [weak self] _, _ in
            // GhosttyKit publishes on the main thread. Taken up in the same turn, the jump never shows by itself.
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { self?.takePicture() }
        }
    }

    /// The finger or its coast moved the text by `rows`, toward older content if positive. The result is the wheel
    /// reports to send.
    func move(by rows: Double) -> Int {
        let reports = scroll.move(by: rows, at: CACurrentMediaTime())
        show()
        ensureDisplayLink()
        return reports
    }

    func shouldLand(velocity: Double) -> Bool {
        scroll.shouldLand(velocity: velocity)
    }

    /// The finger let go, or its coast is ending at `velocity` rows a second.
    func land(velocity: Double) -> Int {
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
        (late, lastWanted, lastAvailable) = (0, 0, 0)
    }

    // MARK: Pictures

    private func takePicture() {
        guard let rendererLayer, let source = GhosttyIOSurfaceFrame.iosurface(from: rendererLayer) else { return }
        let started = GhosttyRuntimeTrace.perfEnabled ? CACurrentMediaTime() : 0
        guard let copy = copy(of: source), let rows = GhosttyTerminalRowHashes.rows(of: copy, cellPixels: cellPixels)
        else { return cancel() }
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
            region = region.map {
                min($0.lowerBound, shift.region.lowerBound) ..< max($0.upperBound, shift.region.upperBound)
            } ?? shift.region
            scroll.arrive(shift.rows, at: CACurrentMediaTime())
            add(copy, rows, at: scroll.arrived)
        } else if isAnotherText(rows, than: last.rows) {
            restart(with: copy, rows)
        } else {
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
        (late, lastWanted, lastAvailable) = (0, 0, 0)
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
        if pictures.count > Self.keptPictures { pictures.removeFirst().layer.removeFromSuperlayer() }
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
        let available = min(max(wanted, Double(places.min() ?? 0)), Double(places.max() ?? 0))
        // A jump that came late lets the text go further at once than the finger went: that is made up over a moment.
        late *= exp(-elapsed / Self.catchUpTime)
        let gained = available - lastAvailable
        let ahead = gained - (wanted - lastWanted)
        if gained * ahead > 0 { late += abs(ahead) < abs(gained) ? ahead : gained }
        lastWanted = wanted
        lastAvailable = available
        let shown = available - late

        guard let region, let newest = pictures.last else { return }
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
        show()
        guard scroll.isAtRest(at: now), abs(late) < 0.02 else { return }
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
