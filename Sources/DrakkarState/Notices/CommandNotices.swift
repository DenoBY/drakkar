import DrakkarModel
import Foundation

/// A command of a plain shell that ran for a long time and ended while its tab was out of sight.
package struct FinishedCommand: Sendable, Hashable {
    /// How long a command runs before its end is told.
    package static let longRun: Duration = .seconds(30)

    /// The command line, as the shell put it in the tab's title.
    package var command: String
    /// The exit status; `nil` when the shell did not tell it.
    package var exitCode: Int?
    package var duration: Duration

    package init(command: String, exitCode: Int?, duration: Duration) {
        self.command = command
        self.exitCode = exitCode
        self.duration = duration
    }

    /// True when it exited with an error.
    package var failed: Bool {
        exitCode.map { $0 != 0 } ?? false
    }

    /// `npm run build finished in 2m 14s`, `npm test failed in 48s`.
    package var title: String {
        "\(command) \(failed ? "failed" : "finished") in \(Self.span(duration))"
    }

    /// `Exit code 1` for a failed command, the red line under its title; `nil` for one that passed.
    package var alert: String? {
        guard failed, let exitCode else { return nil }
        return "Exit code \(exitCode)"
    }

    /// `48s`, `2m 14s`, `2m`, `1h 3m`.
    package static func span(_ duration: Duration) -> String {
        let seconds = Int(duration.components.seconds)
        guard seconds >= 60 else { return "\(seconds)s" }
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        guard minutes >= 60 else { return rest == 0 ? "\(minutes)m" : "\(minutes)m \(rest)s" }
        let (hours, left) = minutes.quotientAndRemainder(dividingBy: 60)
        return left == 0 ? "\(hours)h" : "\(hours)h \(left)m"
    }
}

/// A workspace's setup that failed: the command, how it ended and the last line it printed.
package struct SetupFailedNotice: Sendable, Hashable {
    /// The workspace's name.
    package var workspace: String
    /// The workspace's folder, whose strip Show setup and Retry act on.
    package var path: URL
    /// The machine the workspace is on: a folder of a server's place can have the path of one on this Mac.
    package var host: HostID
    /// The setup's first command, such as `npm ci`; empty when it has none.
    package var command: String
    /// The exit status; `nil` when the setup did not start.
    package var code: Int32?
    /// The last line the setup printed, or why it did not start; `nil` for none.
    package var error: String?

    package init(workspace: String, path: URL, host: HostID, command: String, code: Int32?, error: String?) {
        self.workspace = workspace
        self.path = path
        self.host = host
        self.command = command
        self.code = code
        self.error = error
    }

    /// `Setup failed in fix-login`.
    package var title: String {
        "Setup failed in \(workspace)"
    }

    /// How the command ended after it: `exited with 1`, `did not run`.
    package var outcome: String {
        code.map { "exited with \($0)" } ?? "did not run"
    }

    /// `npm ci exited with 1`, or the outcome alone without a command.
    package var detail: String {
        command.isEmpty ? outcome.prefix(1).uppercased() + outcome.dropFirst() : "\(command) \(outcome)"
    }

    /// The last line of `output` with text, as the notice's red line: `npm ERR! ERESOLVE …`.
    package static func lastLine(of output: String) -> String? {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }
}
