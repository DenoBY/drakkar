import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct AgentLaunches: Sendable {
    let adapters: HostAgentAdapters
    let files: AgentLaunchFileKeeper
    let sessions: AutomationSessions

    /// The terminal of the agent `params` asks the host to launch.
    ///
    /// A clean start in the Scratch folder (``HostAgentSetup/scratch``) makes the folder first.
    ///
    /// - Throws: `refused(.notOnThisMachine)` on a host that launches no agents of its own, such as this Mac's,
    ///   before its hooks listen, and for an agent it does not set up or has written no files for;
    ///   `agentSetup(_, .notInstalled)` before its program is installed; `internal` for a clean start without
    ///   its settings, which would bring the agent the regular ones, a Scratch folder the disk did not make, and
    ///   settings that could not be written for a new proxy.
    func terminal(for params: AgentRunParams, on engine: isolated some AgentLaunchEngine) async throws(HostError)
        -> TerminalOpenParams
    {
        guard let launched = adapters[params.agent], let setup = launched.setup,
            await files.has(params.agent)
        else {
            throw .refused(.notOnThisMachine)
        }
        guard let program = setup.program() else { throw .agentSetup(params.agent, .notInstalled) }
        let written = try await files.current(of: params.agent, environment: { setup.agentSettingsEnvironment() })
        if case .automationSession(let item) = params.profile {
            return try await automationTerminal(
                for: params,
                item: item,
                parts: HostAgentLaunch.Parts(
                    agent: launched.agent,
                    program: program,
                    files: written,
                    pluginFolder: nil,
                    environment: setup.agentEnvironment(),
                    sessionByWorkspaceID: false
                )
            )
        }
        var pluginFolder: String?
        var bound: ConnectionTarget?
        var scratchFolder: String?
        if case .clean = params.profile {
            guard written.cleanSettings != nil else { throw .internal }
            let scratch = setup.scratch
            if params.placement.workspace == nil, Self.samePath(params.cwd, scratch.path(percentEncoded: false)) {
                bound = .scratch
                scratchFolder = scratch.path(percentEncoded: false)
                do {
                    try FileManager.default.createDirectory(
                        at: scratch,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                } catch {
                    throw .internal
                }
            }
        } else if let project = params.placement.workspace?.project {
            pluginFolder = await engine.flowPluginFolder(ofProject: project)
            bound = .project(project)
        }
        // The plain secrets bound to its project, every one for Scratch, under everything the launch sets itself.
        var secrets: [String: String] = [:]
        if let bound { secrets = await engine.connectionEnvironment(for: bound) }
        let terminal = try HostAgentLaunch.terminal(
            for: params,
            parts: HostAgentLaunch.Parts(
                agent: launched.agent,
                program: program,
                files: written,
                pluginFolder: pluginFolder,
                environment: secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
                    .merging(setup.agentEnvironment()) { _, setup in setup },
                sessionByWorkspaceID: Self.liesByWorkspaceID(params, setup: setup)
            )
        )
        if let scratchFolder { engine.startedInScratch(params.placement.agentID, folder: scratchFolder) }
        return terminal
    }

    private nonisolated(nonsending) func automationTerminal(
        for params: AgentRunParams,
        item: UUID,
        parts: HostAgentLaunch.Parts
    ) async throws(HostError) -> TerminalOpenParams {
        // Its settings only report its status: without them it would get the regular ones.
        guard parts.files.cleanSettings != nil else { throw .internal }
        var parts = parts
        parts.automationSession = try await sessions.launch(
            item: item,
            start: params.session,
            agentID: params.placement.agentID
        )
        return try HostAgentLaunch.terminal(for: params, parts: parts)
    }

    /// True when `path` and `other` name the same folder, whatever slash ends them.
    private static func samePath(_ path: String, _ other: String) -> Bool {
        PathKey.plain(path) == PathKey.plain(other)
    }

    /// True when the session `params` resumes or forks is only in the folder named after its workspace's id.
    private static func liesByWorkspaceID(_ params: AgentRunParams, setup: any HostAgentSetup) -> Bool {
        let session: String
        switch params.session {
        case .resume(let id), .fork(let id, _): session = id
        case .new, .request: return false
        }
        guard let id = params.placement.workspace?.id.flatMap(UUID.init(uuidString:)) else { return false }
        return setup.liesByWorkspaceID(session: session, workspace: id)
    }
}
