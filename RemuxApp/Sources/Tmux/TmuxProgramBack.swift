/// Takes the program in a pane back to the screen it was opened from: a Claude Code session to the agents list
/// (`claude agents`) it was opened from.
///
/// The key is Ctrl+Z, which goes back whatever the session shows, where the left arrow moves the cursor in a draft and
/// changes values in a dialog. In the list itself Ctrl+Z suspends the program, and with it the shell loop or command the
/// pane was made with, so it must never arrive there. Only tmux knows what the pane shows as the key gets to it, so
/// tmux decides, in the one command that sends the key: plain, never `if-shell`, whose nested commands add blocks.
enum TmuxProgramBack {
    /// Answers 1 when the program can be taken back now, and changes nothing.
    static func query(paneID: TmuxPaneID) -> String {
        "display-message -p -t %\(paneID.rawValue) '\(isOffered)'"
    }

    /// Sends the key as often as `isOffered` says, 1 or 0 times. tmux refuses 0 as a repeat count, and a tmux that takes
    /// no format there refuses the format: either way it answers with an error and sends nothing.
    static func command(paneID: TmuxPaneID) -> String {
        "send-keys -N '#{?\(isOffered),1,0}' -t %\(paneID.rawValue) C-z"
    }

    private static let isOffered = all([
        // The pane was made to show the list. One where it was typed into a shell can't be told from one where a session
        // of its own was, which Ctrl+Z would suspend.
        "#{m:*claude agents*,#{pane_start_command}}",
        // Claude Code runs in it, under its name or its version's, and not the shell around it.
        "#{m/r:^(claude|[0-9]+[.][0-9]+[.][0-9]+)$,#{pane_current_command}}",
        // It has taken the screen: until it does, the terminal itself suspends it on Ctrl+Z.
        "#{alternate_on}",
        // It shows a session: the list's title is "claude agents", also with a count before it, and a session's its name.
        "#{!:#{m:*claude agents*,#{pane_title}}}",
        // Copy mode would take the key.
        "#{!:#{pane_in_mode}}",
    ])

    /// Two at a time, which every version of tmux takes.
    private static func all(_ conditions: [String]) -> String {
        conditions.dropLast().reversed().reduce(conditions.last ?? "1") { "#{&&:\($1),\($0)}" }
    }
}
