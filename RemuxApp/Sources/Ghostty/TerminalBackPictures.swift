import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The screen a session's program goes back to, as it was last seen, for the page beneath in a swipe back. Only the last
/// one is kept. It outlives the app in its caches, or the first swipe after a launch would uncover an empty page; the file
/// can't be read while the phone is locked.
@MainActor
final class TerminalBackPictures {
    static let shared = TerminalBackPictures(
        folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TerminalBack", isDirectory: true)
    )

    private let folder: URL?
    private var last: (key: UUID, image: CGImage)?
    /// Reading and writing, one after another.
    private(set) var work: Task<Void, Never>?

    init(folder: URL?) {
        self.folder = folder
    }

    func picture(_ key: UUID) -> CGImage? {
        last?.key == key ? last?.image : nil
    }

    func keep(_ frame: GhosttyIOSurfaceFrame, _ key: UUID) {
        guard let image = try? frame.image() else { return }
        last = (key, image)
        queue { folder in
            try? Self.write(image, key, in: folder)
        }
    }

    /// Brings back the picture an earlier launch kept.
    func load(_ key: UUID) {
        guard last?.key != key else { return }
        queue { [weak self] folder in
            guard let image = Self.read(key, in: folder) else { return }
            await self?.take(image, key)
        }
    }

    func forget() {
        last = nil
        queue { try? FileManager.default.removeItem(at: $0) }
    }

    private func take(_ image: CGImage, _ key: UUID) {
        guard last?.key != key else { return }
        last = (key, image)
    }

    private func queue(_ job: @escaping @Sendable (URL) async -> Void) {
        guard let folder else { return }
        work = Task.detached(priority: .utility) { [work] in
            await work?.value
            await job(folder)
        }
    }

    private nonisolated static func file(_ key: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent("\(key.uuidString).png")
    }

    private nonisolated static func write(_ image: CGImage, _ key: UUID, in folder: URL) throws {
        let data = NSMutableData()
        guard let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(png, image, nil)
        guard CGImageDestinationFinalize(png) else { return }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = file(key, in: folder)
        try (data as Data).write(to: file, options: [.atomic, .completeFileProtection])
        for other in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where other.lastPathComponent != file.lastPathComponent {
            try files.removeItem(at: other)
        }
    }

    private nonisolated static func read(_ key: UUID, in folder: URL) -> CGImage? {
        // Decoded here, not on the main thread as the swipe begins.
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateWithURL(file(key, in: folder) as CFURL, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
    }
}
