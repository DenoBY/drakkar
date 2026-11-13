import DrakkarCore
import DrakkarModel
import Foundation

/// What an agent of an automation works with, in a run or in a session that goes on from one.
package enum AutomationAgentServers {
    /// The tools an agent of `automation` has.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - folders: The folders of the connections.
    /// - Returns: The tools.
    package static func tools(of automation: Automation, folders: Set<String>) -> [AgentHeadlessTool] {
        AutomationInboxTools.always + automation.tools.compactMap { AgentHeadlessTool(name: $0, folders: folders) }
    }

    /// Fails when the automation takes a connection its project may not reach, by a tool or by `secret_from`.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - connections: The connections.
    /// - Throws: `ConnectionRefusal.boundElsewhere` for the first one.
    package static func checkReach(
        of automation: Automation,
        connections: ConnectionsConfig
    ) async throws(ConnectionRefusal) {
        var names = await serverNames(of: automation, connections: connections)
        if let secret = automation.secretFrom { names.append(secret) }
        try await connections.checkReach(of: names, from: automation.projectPath)
    }

    /// The connections the automation has tools of, each once.
    private static func serverNames(of automation: Automation, connections: ConnectionsConfig) async -> [String] {
        var names: [String] = []
        let folders = await connections.snapshot().folderNames
        for tool in automation.tools.compactMap({ AgentHeadlessTool(name: $0, folders: folders) }) {
            if case .mcp(let server, _) = tool, server != AutomationInboxTools.serverName, !names.contains(server) {
                names.append(server)
            }
        }
        return names
    }

    /// Returns the servers the agent gets: Drakkar's own for this run, and the connections it has tools of.
    ///
    /// None of a folder bound to another project than the automation's.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - run: The run whose results Drakkar's own server takes.
    ///   - folder: Drakkar's Application Support folder.
    ///   - connections: The connections.
    ///   - program: The path of Drakkar's own binary.
    /// - Returns: The servers.
    /// - Throws: `ConnectionRefusal` for the first connection that can't be used.
    package static func servers(
        of automation: Automation,
        run: UUID,
        folder: AppSupportFolder,
        connections: ConnectionsConfig,
        program: String
    ) async throws(ConnectionRefusal) -> [AgentMCPServer] {
        let names = await serverNames(of: automation, connections: connections)
        try await connections.checkReach(of: names, from: automation.projectPath)
        let servers = try await connections.agentServers(named: names, program: program)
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
            + servers.map { server in
                guard case .stdio(var stdio) = server.transport else { return server }
                stdio.env.merge(folderVariable) { _, new in new }
                return AgentMCPServer(name: server.name, transport: .stdio(stdio))
            }
    }

    /// Gives the SSH connections among `servers` the label of the run under way.
    ///
    /// Stopping the run then stops their `ssh` too. Only a run's servers get it: a session that goes on after its run
    /// must not be stopped by its label.
    ///
    /// - Parameters:
    ///   - servers: The servers of the run's agent.
    ///   - run: The run's label.
    ///   - program: The path of Drakkar's own binary.
    /// - Returns: The servers, the SSH ones labeled.
    package static func labeling(_ servers: [AgentMCPServer], run: String, program: String) -> [AgentMCPServer] {
        servers.map { server in
            guard case .stdio(var stdio) = server.transport, stdio.command == program,
                stdio.args.first == ConnectionCommand.ssh
            else { return server }
            stdio.env[DrakkarEnvironment.automationRun] = run
            return AgentMCPServer(name: server.name, transport: .stdio(stdio))
        }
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
