import DrakkarCore
import DrakkarModel
import Foundation

/// What an agent of an automation works with, in a run or in a session that goes on from one.
package enum AutomationAgentServers {
    /// The tools an agent of `automation` has: Drakkar's own, and the two that reach its connections when it turned
    /// on a tool of one (``AutomationConnectionTools``).
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - folders: The folders of the connections.
    /// - Returns: The tools.
    package static func tools(of automation: Automation, folders: Set<String>) -> [AgentHeadlessTool] {
        AutomationConnectionTools.agentTools(of: automation, folders: folders)
    }

    /// Fails when the automation takes a connection its project may not reach, by a tool or as a secret.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - connections: The connections.
    /// - Throws: `ConnectionRefusal.notBoundToProject` for the first one.
    package static func checkReach(
        of automation: Automation,
        connections: ConnectionsConfig
    ) async throws(ConnectionRefusal) {
        let names = automation.connectionNames(folders: await connections.snapshot().folderNames)
        // Gone, or never allowed: nothing of it may run.
        for name in names { _ = try await connections.allowedConnection(named: name) }
        try await connections.checkReach(of: names, from: automation.projectPath)
    }

    /// Returns the servers the agent gets: Drakkar's own for this run, which also calls the connections it turned on.
    ///
    /// Nothing of a connection is in them: no key reaches the agent's config.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - run: The run whose results Drakkar's own server takes.
    ///   - folder: Drakkar's Application Support folder.
    ///   - connections: The connections.
    ///   - program: The path of Drakkar's own binary.
    /// - Returns: The servers.
    /// - Throws: `ConnectionRefusal` for the first connection its project may not reach.
    package static func servers(
        of automation: Automation,
        run: UUID,
        folder: AppSupportFolder,
        connections: ConnectionsConfig,
        program: String
    ) async throws(ConnectionRefusal) -> [AgentMCPServer] {
        try await checkReach(of: automation, connections: connections)
        // The agent's environment drops Drakkar's variables, and a subcommand must find this data folder.
        let folderVariable = [DrakkarEnvironment.supportFolder: FilePaths.plainPath(of: folder.url)]
        let own = AgentMCPServer(
            name: AutomationInboxTools.serverName,
            transport: .stdio(
                MCPStdioServer(
                    command: program,
                    args: AutomationCommand.mcpRun(runID: run).arguments,
                    env: folderVariable
                )
            )
        )
        return [own]
    }
}

/// The folder of the files terminal sessions of the Inbox keep while they live: their servers' config can hold secrets.
///
/// Apart from a run's files: a new copy of the background program clears those, with these sessions still going. Only
/// the app, of which one runs per data folder, makes these, so at its start whatever is there is left from a crash.
package struct AutomationSessionFolder: Sendable {
    private let url: URL

    /// Takes the folder in `folder`.
    package init(folder: AppSupportFolder) {
        url = folder.url.appending(path: "automation-session-files", directoryHint: .isDirectory)
    }

    /// The folder of the session of an Inbox item.
    package func files(ofItem item: UUID) -> URL {
        url.appending(path: item.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// Removes the files of the session of an Inbox item.
    package func remove(ofItem item: UUID) {
        try? FileManager.default.removeItem(at: files(ofItem: item))
    }

    /// Removes the files of every session.
    package func removeAll() {
        try? FileManager.default.removeItem(at: url)
    }
}
