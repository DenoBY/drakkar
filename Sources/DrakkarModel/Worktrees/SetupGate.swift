/// What a new workspace's setup does under the user's answers to "Run this setup?", the same on the Mac's window and in
/// a host's engine.
package enum SetupGate: Sendable, Hashable {
    /// It runs: the commands are the user's own or approved exactly as they are now.
    case runs
    /// It waits for "Run this setup?": the user neither approved nor skipped the commands, or skipped them while a
    /// question about them is open again, which it joins.
    case waits
    /// It does not run and is recorded as not run: the user answered Skip for exactly these commands.
    case skips
}

extension ProjectPreferences {
    /// What a new workspace's setup with `commands` does.
    ///
    /// - Parameters:
    ///   - commands: The commands that run only once approved, with the fingerprints of `.drakkar/workspace/`; `nil`
    ///     for the user's own.
    ///   - asked: The commands of the project's open "Run this setup?" questions.
    /// - Returns: Whether the setup runs, waits for an answer or is skipped.
    package func setupGate(for commands: WorkspaceCommands?, asked: [WorkspaceCommands]) -> SetupGate {
        guard let commands, !approvedCommands.contains(commands) else { return .runs }
        guard skippedCommands.contains(commands), !asked.contains(commands) else { return .waits }
        return .skips
    }
}
