import DrakkarModel
import DrakkarProtocol

protocol AgentLaunchEngine: AreaEngine {
    func flowPluginFolders(ofProject project: String, agent: AgentKind) async -> [String]
    func connectionEnvironment(for target: ConnectionTarget) async -> [String: String]
    func startedInScratch(_ agentID: String, folder: String)
}

extension HostEngine: AgentLaunchEngine {
    func flowPluginFolders(ofProject project: String, agent: AgentKind) async -> [String] {
        await flows.pluginFolders(of: [project], on: self).first { $0.agent == agent }?.folders ?? []
    }

    func connectionEnvironment(for target: ConnectionTarget) async -> [String: String] {
        await tools.connections.environment(for: target, on: self)
    }

    func startedInScratch(_ agentID: String, folder: String) { turns.startedInScratch(agentID, folder: folder) }

    func agentTerminal(for params: AgentRunParams) async throws(HostError) -> AgentTerminal {
        try await launches.terminal(for: params, on: self)
    }

    /// Gives the engine the files the agent of `kind` starts with, written for the hook port its daemon listens on now.
    package func useAgentFiles(_ files: AgentLaunchFiles, for kind: AgentKind) async {
        await launches.files.use(files, for: kind)
    }

    /// Writes the files the agent of `kind` starts with by `write`, the proxy the client gave in its settings, and
    /// writes them again when that proxy changes.
    ///
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    package func useAgentFiles(
        for kind: AgentKind,
        writing write: @escaping AgentFilesWriter
    ) async throws(AgentFileFailure) {
        let setup = adapters[kind]?.setup
        try await launches.files.use(
            writing: write,
            environment: { setup?.agentSettingsEnvironment() ?? [:] },
            for: kind
        )
    }
}
