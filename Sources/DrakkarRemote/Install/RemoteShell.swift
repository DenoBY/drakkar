/// Short commands on a machine, over the way its link already signed in: the setup's check and install.
package protocol RemoteShell: Sendable {
    /// Runs `command` on the machine with `input` on its stdin, to its end.
    ///
    /// - Parameters:
    ///   - command: The command line, built on the Mac.
    ///   - input: The bytes its stdin gets, then the end of stdin.
    ///   - limit: How long it may take once signed in; `nil` for as long as bytes keep moving, such as an upload over
    ///     a slow link: a run that sends and gets nothing for a while stops with `.timedOut`. A sign-in the user is
    ///     answering is not bounded by it.
    /// - Returns: How it ended and what it printed.
    /// - Throws: `SSHFailure` when the machine cannot be reached; `.timedOut` past `limit`; `.cancelled` when the
    ///   task is cancelled. Either stops the command.
    func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure) -> RemoteRun
}

/// How a command on a machine ended.
package struct RemoteRun: Sendable, Hashable {
    /// The exit status: the command's, or 255 for ssh's own error.
    package var status: Int32
    /// What it printed on stdout.
    package var output: String
    /// The end of what it and ssh printed on stderr.
    package var errors: String

    package init(status: Int32, output: String, errors: String) {
        self.status = status
        self.output = output
        self.errors = errors
    }
}
