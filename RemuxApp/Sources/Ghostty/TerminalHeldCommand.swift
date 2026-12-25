import Foundation

/// The command a held row belongs to, as the one line it was before the program on screen wrapped it.
///
/// A full-screen program wraps its text itself, so the terminal only has rows. Two rows are taken for one wrapped line
/// when the lower one's first word wouldn't have fitted on the upper one. Two commands under each other look just the
/// same when the first happens to end that close to the edge; nothing on screen tells them apart.
struct TerminalHeldCommand: Equatable {
    let text: String
    /// Where it starts and ends on screen.
    let first: GhosttyTerminalCell
    /// With each character counted as one cell: characters two cells wide put its real end further right.
    let last: GhosttyTerminalCell
    /// Its text in the last of its rows.
    let lastRowText: String

    /// A line that starts with `!` is a command and nothing else, so a hold selects all of it. Any other line can be
    /// prose, where a hold selects the word to copy.
    var isPlainlyCommand: Bool { text.hasPrefix("!") && text.count > 1 }

    /// What the reader has selected since, given as the text of the rows it spans: as one line where it stays within the
    /// command, otherwise as it is. Nil when only blanks are selected.
    func selected(_ selection: String) -> String? {
        let selection = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selection.contains(where: \.isNewline) else { return selection.isEmpty ? nil : selection }
        // The rows break the line, pad it and indent it, but only with blanks.
        let characters = text.indices.filter { !text[$0].isWhitespace }
        let part = characters.map { text[$0] }.firstRange(of: selection.filter { !$0.isWhitespace })
        return part.map { String(text[characters[$0.lowerBound] ... characters[$0.upperBound - 1]]) } ?? selection
    }

    /// Whether `selection`, which starts where the command does, reaches its end.
    func isWhole(_ selection: String) -> Bool {
        selection.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } == lastRowText
    }

    /// Whether something stands right before a program's cursor, which text put in there would run into.
    static func needsSpace(rows: [String], cursor: GhosttyTerminalCell) -> Bool {
        guard cursor.column > 0, let row = rows.dropFirst(Int(cursor.row)).first else { return false }
        return row.dropFirst(Int(cursor.column) - 1).first?.isWhitespace == false
    }

    /// `rows` are the terminal's, from the top, and `columns` is the width the program wraps at. Nil when nothing is
    /// on the held row, or when the command runs past the part of the program's text that is on screen. Each character
    /// counts as one column.
    static func find(rows: [String], heldRow: Int, columns: Int) -> TerminalHeldCommand? {
        // While it is scrolled back, Claude Code keeps the person's last message in the first row, above the text.
        let top = rows.first.map { Row($0).mark == "❯" } == true ? 1 : 0
        guard heldRow >= top, heldRow < rows.count else { return nil }
        let block = block(around: heldRow, in: rows, from: top)
        guard let base = block.map({ Row(rows[$0]).indent }).min() else { return nil }
        let opening = Row(rows[block.lowerBound])
        // Claude Code keeps the last column free beside what the person wrote.
        let columns = opening.mark == "❯" ? columns - 1 : columns

        var line = Line(opening, at: block.lowerBound, base: base)
        for index in block.dropFirst() {
            let row = Row(rows[index])
            if line.takes(row, columns: columns) { continue }
            if index > heldRow { break }
            line = Line(row, at: index, base: base)
        }

        let startsAboveScreen = line.first == top && !Row(rows[top]).opensBlock
        let endsBelowText = rows.indices.contains(line.last + 1) && endsText(rows[line.last + 1])
        guard !line.text.isEmpty, !startsAboveScreen, !endsBelowText else { return nil }
        return TerminalHeldCommand(
            text: line.text,
            first: GhosttyTerminalCell(row: UInt64(line.first), column: UInt16(clamping: line.firstColumn)),
            last: GhosttyTerminalCell(row: UInt64(line.last), column: UInt16(clamping: line.lastColumn)),
            lastRowText: line.lastRowText
        )
    }

    /// The rows around `heldRow` with no blank row, end of the text or start of another message between them.
    private static func block(around heldRow: Int, in rows: [String], from top: Int) -> Range<Int> {
        func isText(_ index: Int) -> Bool {
            index >= top && index < rows.count && !rows[index].allSatisfy(\.isWhitespace) && !endsText(rows[index])
        }
        guard isText(heldRow) else { return heldRow ..< heldRow }
        var first = heldRow
        while !Row(rows[first]).opensBlock, isText(first - 1) { first -= 1 }
        var end = heldRow + 1
        while isText(end), !Row(rows[end]).opensBlock { end += 1 }
        return first ..< end
    }

    /// The line drawn above an input line, which can carry a title, or the row Claude Code covers with the way back
    /// down ("Jump to bottom (click) ↓") while it is scrolled back.
    private static func endsText(_ row: String) -> Bool {
        row.drop(while: \.isWhitespace).hasPrefix("───") || row.contains("↓")
    }

    /// A row without the mark that opens a message and without the spaces that pad it.
    private struct Row {
        private static let marks: Set<Character> = ["⏺", "●", "❯", "⎿"]

        let mark: Character?
        let indent: Int
        let text: String

        var opensBlock: Bool { mark != nil }

        init(_ row: String) {
            let content = row.drop(while: \.isWhitespace)
            mark = content.first.flatMap { Self.marks.contains($0) ? $0 : nil }
            let unmarked = (mark == nil ? content : content.dropFirst()).drop(while: \.isWhitespace)
            indent = row.count - unmarked.count
            text = unmarked.trimmingCharacters(in: .whitespaces)
        }

        /// The number or bullet of a list item, with the spaces after it.
        var listMarker: Substring {
            text.prefixMatch(of: /(?:\d+\.|[-*•])\s+/)?.output ?? ""
        }
    }

    /// One line of the program's text, put together from the rows it was wrapped onto.
    private struct Line {
        private(set) var text: String
        let first: Int
        private(set) var last: Int
        let firstColumn: Int
        var lastColumn: Int { lastRow.indent + lastRow.text.count - 1 }
        var lastRowText: String { first == last ? text : lastRow.text }
        /// Where the rows it is wrapped onto start: a program starts them where its text starts, whatever the line's
        /// own indent, and under the text of a list item.
        private let hang: Int
        private var lastRow: Row

        init(_ row: Row, at index: Int, base: Int) {
            let marker = row.listMarker
            text = String(row.text.dropFirst(marker.count))
            first = index
            last = index
            firstColumn = row.indent + marker.count
            hang = marker.isEmpty ? base : row.indent + marker.count
            lastRow = row
        }

        /// Adds `row` if the line goes on in it.
        mutating func takes(_ row: Row, columns: Int) -> Bool {
            if text.hasSuffix("\\"), !text.hasSuffix("\\\\") {
                text = text.dropLast().trimmingCharacters(in: .whitespaces) + " " + row.text
            } else if let separator = separator(before: row, columns: columns) {
                text += separator + row.text
            } else if ["&&", "||", "|"].contains(where: text.hasSuffix) {
                text += " " + row.text
            } else {
                return false
            }
            last += 1
            lastRow = row
            return true
        }

        /// What the wrap took out between the last row and `row`; nil when `row` isn't the last one's wrap.
        private func separator(before row: Row, columns: Int) -> String? {
            // The next item of a numbered list can follow a command without a blank row.
            guard row.indent == hang, row.listMarker.first?.isNumber != true else { return nil }
            let end = lastRow.indent + lastRow.text.count
            let word = row.text.prefix { !$0.isWhitespace }
            if end >= columns {
                // Only a word longer than a whole row is cut in two.
                let cut = lastRow.text.reversed().prefix { !$0.isWhitespace }
                return cut.count + word.count > columns - hang ? "" : " "
            }
            return end + 1 + word.count > columns ? " " : nil
        }
    }
}
