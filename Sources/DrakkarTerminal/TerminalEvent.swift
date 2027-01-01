import DrakkarModel
import Foundation

/// What a terminal surface runs and where.
package struct TerminalLaunch: Sendable, Hashable {
    /// Command line run through the shell; `nil` starts the user's login shell.
    ///
    /// libghostty keeps a pane with a command open after the command exits, until a key is
    /// pressed; a login shell closes its pane as soon as it exits.
    package var command: String?
    /// Starting directory; `nil` is the home directory.
    package var workingDirectory: URL?
    /// Extra environment variables on top of the app's environment.
    package var environment: [String: String]
    /// Text typed into the terminal right after start.
    package var initialInput: String?
    /// Who tells the user that the command exited.
    package var exitNotice: ExitNotice

    /// Who tells the user that a pane's command exited.
    package enum ExitNotice: Sendable, Hashable {
        /// libghostty prints "Process exited. Press any key to close the terminal." in the pane.
        case terminal
        /// The app shows its own notice; the pane prints nothing.
        case app
    }

    /// Describes a launch; every value has a plain-shell default.
    package init(
        command: String? = nil,
        workingDirectory: URL? = nil,
        environment: [String: String] = [:],
        initialInput: String? = nil,
        exitNotice: ExitNotice = .terminal
    ) {
        self.command = command
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.initialInput = initialInput
        self.exitNotice = exitNotice
    }
}

/// Something the program in a terminal did that the app may show.
package enum TerminalEvent: Sendable, Equatable {
    /// libghostty created the terminal and started its program.
    case started
    /// libghostty refused to create the terminal; nothing runs until ``TerminalView/retryStart()``
    /// or a move to another window succeeds.
    case startFailed
    /// The title set by the program (OSC 0/2) or by shell integration.
    case titleChanged(String)
    /// The working directory reported by the shell (OSC 7).
    case workingDirectoryChanged(String)
    /// The program rang the bell.
    case bell
    /// The program asked for a desktop notification (OSC 9 / OSC 777).
    case desktopNotification(title: String, body: String)
    /// The progress the program reports (OSC 9;4); `nil` when it is cleared.
    case progress(TerminalProgress?)
    /// A shell command finished; needs shell integration.
    case commandFinished(exitCode: Int?, duration: Duration)
    /// The child process exited.
    ///
    /// On macOS the code is often the one of the `login` wrapper, not of the command.
    case childExited(exitCode: UInt32, runtime: Duration)
    /// libghostty wants the surface closed, usually because the process exited.
    case closeRequested(processAlive: Bool)
    /// The user opened a link (⌘-click); the app decides where it goes.
    case openURL(String)
    /// The view gained or lost keyboard focus.
    case focusChanged(Bool)
    /// The terminal has a new number of columns or rows: the view was resized or the font changed.
    case gridSizeChanged(TerminalGridSize)
    /// The user typed or pasted text into the program, or Drakkar put some at its prompt without Return.
    case textEntered
    /// The user pressed a key programs take for an answer; a digit, which is text too, comes only as this.
    case answerKeyPressed(TerminalKey)
}

/// The size of a terminal in character cells.
package nonisolated struct TerminalGridSize: Sendable, Hashable {
    package var columns: Int
    package var rows: Int

    package init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

/// Progress reported by a program through OSC 9;4.
package struct TerminalProgress: Sendable, Equatable {
    /// How the progress should look.
    package enum State: Sendable, Equatable {
        case normal, error, indeterminate, paused
    }

    /// How the progress should look.
    package let state: State
    /// Percent done, `0...100`, or `nil` when the program gave no value.
    package let percent: Int?
}
