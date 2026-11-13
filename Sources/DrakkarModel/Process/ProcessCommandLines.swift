/// Reads what a process was started with, to name the program running in a pane.
package protocol ProcessCommandLines: Sendable {
    /// Returns the arguments `pid` was started with; `nil` when the process is gone or not the user's.
    func arguments(of pid: Int32) -> [String]?

    /// Returns the value of the variable `name` in the environment `pid` was started with, or that it is not set or
    /// the environment cannot be read.
    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup

    /// Returns whether `pid` is the terminal's own shell rather than a program it started.
    ///
    /// A shell running a builtin, a loop or a function is itself in front of the terminal.
    func isSessionShell(_ pid: Int32) -> Bool
}
