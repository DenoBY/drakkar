import Foundation

/// What "Close the pane?" asks about: a shell pane with a program running in front of the shell.
package struct PaneCloseRequest: Sendable, Hashable {
    package var tabID: UUID
    package var paneID: UUID
    /// The program's command line without its folder, such as `nvim src/main.py`; `nil` when it
    /// could not be read.
    package var program: String?
}

/// What runs in a pane's terminal when ⌘W is pressed, as the terminal tells it.
package enum PaneForeground: Sendable, Hashable {
    /// The shell waits at its prompt, or nothing runs any more: closing interrupts nothing.
    case prompt
    /// A program runs in front of the shell; its pid when the terminal knows it.
    case program(pid: Int32?)
    /// A program runs in front of the shell of a server's session, as its host told: its command line, `nil` when the
    /// host could not read it. The helper that shows the session here is none.
    case serverProgram(String?)
}
