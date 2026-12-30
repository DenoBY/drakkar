import DrakkarLocalFiles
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
    let firstFiles: FirstFiles?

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
        -> AgentTerminal
    {
        guard let launched = adapters[params.agent], let setup = launched.setup,
            await files.has(params.agent)
        else {
            throw .refused(.notOnThisMachine)
        }
        guard let program = setup.program() else { throw .agentSetup(params.agent, .notInstalled) }
        var written = try await files.current(of: params.agent, environment: { setup.agentSettingsEnvironment() })
        if case .automationSession(let item) = params.profile {
            return try await automationTerminal(
                for: params,
                item: item,
                parts: HostAgentLaunch.Parts(
                    agent: launched.agent,
                    program: program,
                    files: written,
                    flowFolders: [],
                    environment: setup.agentEnvironment(),
                    sessionByWorkspaceID: false
                )
            )
        }
        var flowFolders: [String] = []
        var bound: ConnectionTarget?
        var scratchFolder: String?
        if case .clean = params.profile {
            guard written.allowCleanStart else { throw .internal }
            let scratch = ScratchFolder(url: setup.scratch)
            if params.placement.workspace == nil, try scratch.make(for: params.cwd) {
                bound = .scratch
                scratchFolder = scratch.path
            }
        } else if let project = params.placement.workspace?.project {
            flowFolders = await engine.flowPluginFolders(ofProject: project, agent: params.agent)
            bound = .project(project)
        }
        if params.profile == .regular, let session = params.session.earlierSession {
            written.files = await launched.files(
                written.files,
                goingOnWith: session,
                in: params.cwd,
                besides: (params.placement.workspace?.addedFolders ?? []) + flowFolders
            )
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
                flowFolders: flowFolders,
                environment: secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
                    .merging(setup.agentEnvironment()) { _, setup in setup },
                sessionByWorkspaceID: Self.liesByWorkspaceID(params, setup: setup),
                firstFiles: firstFiles
            )
        )
        if let scratchFolder { engine.startedInScratch(params.placement.agentID, folder: scratchFolder) }
        return terminal
    }

    private nonisolated(nonsending) func automationTerminal(
        for params: AgentRunParams,
        item: UUID,
        parts: HostAgentLaunch.Parts
    ) async throws(HostError) -> AgentTerminal {
        // Its settings only report its status: without them it would get the regular ones.
        guard parts.files.allowCleanStart else { throw .internal }
        var parts = parts
        parts.automationSession = try await sessions.launch(
            item: item,
            start: params.session,
            agentID: params.placement.agentID
        )
        return try HostAgentLaunch.terminal(for: params, parts: parts)
    }

    /// True when the session `params` resumes or forks is only in the folder named after its workspace's id.
    private static func liesByWorkspaceID(_ params: AgentRunParams, setup: any HostAgentSetup) -> Bool {
        guard let session = params.session.earlierSession,
            let id = params.placement.workspace?.id.flatMap(UUID.init(uuidString:))
        else { return false }
        return setup.liesByWorkspaceID(session: session, workspace: id)
    }
}
