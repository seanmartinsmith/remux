import XCTest
@testable import Remux

/// Screens laid out as a coding agent lays out its answers, in a terminal of 49 columns.
final class TerminalHeldCommandTests: XCTestCase {
    private func held(_ screen: String, row: Int, columns: Int = 49) -> String? {
        TerminalHeldCommand.text(rows: screen.components(separatedBy: "\n"), heldRow: row, columns: columns)
    }

    func testAWrappedCommandIsOneLineFromAnyOfItsRows() {
        let screen = """
          Run this:

          ! printf '%s\\n' "one long command that has to
          wrap on a phone" | tee
          /tmp/a-rather-long-name.txt && wc -c
          /tmp/a-rather-long-name.txt

        ✻ Sautéed for 21s
        """
        let command = "! printf '%s\\n' \"one long command that has to wrap on a phone\" | tee /tmp/a-rather-long-name.txt"
            + " && wc -c /tmp/a-rather-long-name.txt"
        for row in 2 ... 5 {
            XCTAssertEqual(held(screen, row: row), command, "row \(row)")
        }
        XCTAssertNil(held(screen, row: 1), "a blank row has no command")
        XCTAssertNil(held(screen, row: 40), "a row below the text has no command")
    }

    func testTheSpacesThatPadARowAreLeftOut() {
        let rows = ["", "  git commit --only docs/a-long-name.md --message", "  shorter   ", ""]
            .map { $0.padding(toLength: 49, withPad: " ", startingAt: 0) }
        XCTAssertEqual(
            TerminalHeldCommand.text(rows: rows, heldRow: 2, columns: 49),
            "git commit --only docs/a-long-name.md --message shorter"
        )
    }

    func testCommandsUnderEachOtherStayApart() {
        let screen = """

          cd ~/Projects/thing
          git status
          git log --oneline
        """
        XCTAssertEqual(held(screen, row: 1), "cd ~/Projects/thing")
        XCTAssertEqual(held(screen, row: 2), "git status")
        XCTAssertEqual(held(screen, row: 3), "git log --oneline")
    }

    func testAWordCutInTwoIsPutBackTogether() {
        // 60 characters on rows that hold 47.
        let word = "https://example.com/" + String(repeating: "abcdefghij", count: 4)
        let screen = "\n  curl\n  \(word.prefix(47))\n  \(word.dropFirst(47)) -o out\n"
        XCTAssertEqual(held(screen, row: 3), "curl \(word) -o out")
    }

    func testWordsThatFillARowKeepTheirSpace() {
        let full = "git commit --only docs/a-long-name.md --amended"
        XCTAssertEqual(full.count, 47)
        XCTAssertEqual(held("\n  \(full)\n  now\n", row: 1), "\(full) now")
    }

    func testALineTheShellReadsOnFromGoesOnInTheNextRow() {
        let screen = """

          docker run \\
              --rm \\
              alpine
          make &&
            make install
          ls
        """
        XCTAssertEqual(held(screen, row: 3), "docker run --rm alpine")
        XCTAssertEqual(held(screen, row: 4), "make && make install")
        XCTAssertEqual(held(screen, row: 6), "ls")
    }

    func testAnIndentedLineWrapsToTheEdgeOfTheText() {
        let screen = """

          for name in one two; do
              echo "a line that is long enough to wrap
          here"
          done
        """
        XCTAssertEqual(held(screen, row: 3), "echo \"a line that is long enough to wrap here\"")
        XCTAssertEqual(held(screen, row: 1), "for name in one two; do")
        XCTAssertEqual(held(screen, row: 4), "done")
    }

    func testAMessageMarkAndAListNumberAreLeftOut() {
        let screen = """
        ⏺ First one
          1. git fetch origin and then look at what came
             in with it
          2. git status
        ❯ next
        """
        XCTAssertEqual(held(screen, row: 0), "First one")
        XCTAssertEqual(held(screen, row: 2), "git fetch origin and then look at what came in with it")
        XCTAssertEqual(held(screen, row: 3), "git status")
        XCTAssertEqual(held(screen, row: 4), "next")
    }

    func testANumberedItemRightBelowACommandIsNotPartOfIt() {
        let command = "git commit --only docs/one.md docs/two.md -m ok"
        XCTAssertEqual(command.count, 47)
        XCTAssertEqual(held("\n  \(command)\n  2. Then push it\n", row: 1), command)
    }

    /// What the person wrote is wrapped a column earlier, so its cut words end there too.
    func testAWordCutInThePersonsOwnMessageIsPutBackTogether() {
        let path = "/" + String(repeating: "abcdefghij/", count: 5)
        let screen = "\n❯ Read \(path.prefix(41))\n  \(path.dropFirst(41)) now\n"
        XCTAssertEqual(held(screen, row: 2), "Read \(path) now")
    }

    func testACommandThatRunsOffTheTextIsNotOffered() {
        let above = """
          the rest of a command
          ls
        """
        XCTAssertNil(held(above, row: 0), "its start can be above the screen")
        XCTAssertEqual(held(above, row: 1), "ls")

        let below = """

          ls
          the first row of a long command
        ───────────────────── title ─
        ❯
        """
        XCTAssertNil(held(below, row: 2), "its end can be below the text")
        XCTAssertNil(held(below, row: 3), "a rule is no command")
        XCTAssertNil(held(below, row: 4), "an empty input line has no command")
        XCTAssertEqual(held(below, row: 1), "ls")
    }

    func testACommandCutOffWhileScrolledBackIsNotOffered() {
        let screen = """
        ❯ Tell me how to put the files on the server, a…
          the rest of a command
          ls

          git status
          docker run \\
            --name   Jump to bottom (click) ↓

        ───────────────────── title ─
        """
        XCTAssertNil(held(screen, row: 0), "the message kept in the first row is cut")
        XCTAssertNil(held(screen, row: 1), "its start can be under the message kept in the first row")
        XCTAssertEqual(held(screen, row: 2), "ls")
        XCTAssertEqual(held(screen, row: 4), "git status")
        XCTAssertNil(held(screen, row: 5), "its end is under the way back down")
        XCTAssertNil(held(screen, row: 6), "the row under the way back down can't be read whole")
    }
}
