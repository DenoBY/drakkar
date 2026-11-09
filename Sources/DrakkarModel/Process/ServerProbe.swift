/// What the processes of a background command do at one moment.
package struct ShellActivity: Sendable, Hashable {
    /// True when its process, or a process it started, listens on a TCP port of its own, outside the system's
    /// range for temporary ports.
    package var listens: Bool
    /// The processor time its processes have used, with that of the processes they waited for.
    package var processorTime: Duration

    package init(listens: Bool, processorTime: Duration = .zero) {
        self.listens = listens
        self.processorTime = processorTime
    }
}

/// Tells what the background commands of an agent do, so the agent does not wait for a server: one never
/// ends on its own.
package protocol ServerProbe: Sendable {
    /// Reads what the commands of `commands` do under process `pid`.
    ///
    /// - Parameters:
    ///   - commands: Shell commands the agent runs in the background, by task id.
    ///   - pid: The agent's process, which started them.
    /// - Returns: What the processes of each command do, by task id; a command with no process under `pid`
    ///   is left out.
    func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity]
}
