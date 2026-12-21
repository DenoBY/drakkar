package enum ClaudeHostFolder {
    /// The folder inside a host's folder for the Claude Code the host installs for its agents.
    package static let name = "claude"
}

extension HostMarks {
    package static let agentFolders = ["\(ClaudeHostFolder.name)/\(folder)"]
}
