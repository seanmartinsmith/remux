import Foundation

/// tmux 3.8 says `%window-close @1` when a window leaves the client's own session. GhosttyKit passes over that line and
/// takes a window off its list only for `%unlinked-window-close @1`, so a closed window would stay in it. This puts the
/// line GhosttyKit knows right behind the one tmux sent; nothing tmux sent is held back or changed.
///
/// tmux sends the same line when one of two links to a window goes; the window then leaves the list although the
/// session still has it.
struct TmuxClosedWindowNotice {
    /// No line that matters here is longer.
    private static let longestLine = 64

    /// The start of the line that is still coming in, which can arrive in pieces.
    private var line: [UInt8] = []
    /// What `%begin` named the block that is open. Until the `%end` or `%error` of the same name every line is a
    /// command's answer, such as a pane's text, and may read like a message.
    private var openBlock: Substring?

    mutating func added(to data: Data) -> Data {
        var result = Data()
        var copied = 0
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var start = 0
            while start < bytes.count {
                let newline = memchr(base + start, 0x0A, bytes.count - start).map { UnsafeRawPointer($0) - base }
                let end = newline ?? bytes.count
                line.append(contentsOf: bytes[start..<min(end, start + Self.longestLine - line.count)])
                guard let newline else { return }
                if let notice = finishLine() {
                    result.append(contentsOf: bytes[copied...newline])
                    result.append(contentsOf: notice.utf8)
                    copied = newline + 1
                }
                start = newline + 1
            }
        }
        guard copied > 0 else { return data }
        result.append(data.dropFirst(copied))
        return result
    }

    private mutating func finishLine() -> String? {
        defer { line.removeAll(keepingCapacity: true) }
        guard line.first == UInt8(ascii: "%"), line.count < Self.longestLine else { return nil }
        let parts = String(decoding: line, as: UTF8.self).split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        if let openBlock {
            if parts[0] == "%end" || parts[0] == "%error", parts[1] == openBlock { self.openBlock = nil }
            return nil
        }
        switch parts[0] {
        case "%begin":
            openBlock = parts[1]
            return nil
        case "%window-close":
            return "%unlinked-window-close \(parts[1])\n"
        default:
            return nil
        }
    }
}
