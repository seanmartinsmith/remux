import Foundation

/// Whether a launch may open the last session by itself. Opening it could be what ends the app, and would then end every
/// launch: a file stands from before it opens until it has held for a while, and a launch that finds one shows Home.
struct LastSessionReopening: Sendable {
    private let mark: URL

    init(rootURL: URL) {
        mark = rootURL.appendingPathComponent("opening-last-session")
    }

    /// False once after a launch that ended while opening it, and whenever no mark can be left.
    func begin() -> Bool {
        guard !FileManager.default.fileExists(atPath: mark.path) else {
            end()
            return false
        }
        return FileManager.default.createFile(atPath: mark.path, contents: nil)
    }

    func end() {
        try? FileManager.default.removeItem(at: mark)
    }
}
