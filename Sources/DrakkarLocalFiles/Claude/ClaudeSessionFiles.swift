import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files Claude Code goes on with when a session of an automation continues in a terminal on this machine: the
/// MCP config of the run's servers and the plugin of the automation's skills, written as a run's are
/// (``ClaudeRunFiles``).
package struct ClaudeSessionFiles {
    /// The automation's folder at its real path, where the session ran.
    package let folder: String
    package let files: AgentSessionFiles

    /// Writes the files.
    ///
    /// - Parameters:
    ///   - servers: The servers the run had.
    ///   - automation: The automation's folder.
    ///   - model: The automation's model, checked here; `nil` for Claude Code's default.
    ///   - folder: The folder of the session's files, owner-only.
    /// - Throws: ``AgentHeadlessRefusal``.
    package init(
        servers: [AgentMCPServer],
        automation: URL,
        model: String?,
        into folder: URL
    ) throws(AgentHeadlessRefusal) {
        if let model { _ = try ClaudeHeadlessCommand.checkedModel(model) }
        let real = PathKey.canonicalOfExistingPart(automation)
        let written = try ClaudeRunFiles(servers: servers, automation: real, files: folder.path(percentEncoded: false))
        self.folder = real
        files = AgentSessionFiles(
            mcpConfig: URL(filePath: written.mcpConfig, directoryHint: .notDirectory),
            plugin: written.plugin.map { URL(filePath: $0, directoryHint: .isDirectory) }
        )
    }
}
