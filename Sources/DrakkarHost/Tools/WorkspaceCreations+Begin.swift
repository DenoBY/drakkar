import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceCreations {
    typealias Begun = WorkspaceToolApplied.BegunInWindow

    func begin(_ plan: AgentBeginnings.Plan, on engine: isolated some CreationsEngine)
        async throws(AgentBeginnings.Stop) -> Begun
    {
        switch plan.place {
        case .newWorkspace(_, let name, let backlogTask):
            return try await makeWorkspace(named: name, backlogTask: backlogTask, plan, on: engine)
        case .folder(let folder, _):
            let start = plan.text.map { AgentStart.request(prompt: $0) } ?? .new()
            return try await startAgent(on: start, in: folder, plan, on: engine)
        case .session(let summary, let project):
            guard DiskFiles.kind(of: summary.cwd) == .folder else {
                throw .refused(AgentBeginRefusal(.folderMissing, "The folder of this chat isn't there any more."))
            }
            let start = AgentStart.resume(sessionID: summary.id)
            guard project != nil else { return try await startInScratch(on: start, plan, on: engine) }
            return try await startAgent(on: start, in: summary.cwd, plan, on: engine)
        case .scratch:
            let start = plan.text.map { AgentStart.request(prompt: $0) } ?? .new()
            return try await startInScratch(on: start, plan, on: engine)
        case .inboxItem(let id):
            return try await goOn(withItem: id, plan, on: engine)
        }
    }

    private func makeWorkspace(
        named name: String,
        backlogTask: Int?,
        _ plan: AgentBeginnings.Plan,
        on engine: isolated some CreationsEngine
    ) async throws(AgentBeginnings.Stop) -> Begun {
        guard let project = plan.project, let text = plan.text else { throw .host(.notFound) }
        guard engine.macSettings?.preferences(of: project.root) != nil else {
            throw .refused(
                AgentBeginRefusal(
                    .notStarted,
                    "This server doesn't have the settings of \(project.name) yet. Open it in Drakkar on your Mac once."
                )
            )
        }
        let task = WorkspaceTaskArguments(
            task: text,
            name: name,
            base: .main,
            projects: (project.rootProjects ?? []).filter { PathKey.normalized($0.path) != project.key }
                .map { WorkspaceTaskArguments.Project(name: $0.name, base: .main) },
            backlogTask: backlogTask,
            agent: plan.agent,
            model: plan.model
        )
        let made = await create(
            [task],
            from: project.main,
            in: project,
            at: nil,
            askedBy: nil,
            begunBy: plan.device,
            on: engine
        )
        guard let entry = made.entries?.first, entry["status"] != "failed", let path = entry["path"]?.stringValue else {
            let reason = made.entries?.first?["error"]?.stringValue ?? made.answer.text
            throw .refused(AgentBeginRefusal(.notStarted, reason))
        }
        return Begun(
            agentID: nil,
            folder: URL(filePath: path, directoryHint: .isDirectory),
            name: entry["workspace"]?.stringValue,
            waitsForSetup: entry["status"] == "waiting_for_setup_approval"
        )
    }

    private func startAgent(
        on start: AgentStart,
        in folder: URL,
        _ plan: AgentBeginnings.Plan,
        on engine: isolated some CreationsEngine
    ) async throws(AgentBeginnings.Stop) -> Begun {
        guard let project = plan.project, let agent = plan.agent else { throw .host(.notFound) }
        let workspace = project.workspace(holding: folder)
        let place = AgentWorkspace(
            project: project.root.path(percentEncoded: false),
            folder: workspace.path.path(percentEncoded: false),
            id: workspace.id?.uuidString,
            addedFolders: Self.added(workspace.group?.leftOut(of: project.nested)),
            projectName: project.name
        )
        let agentID = try await run(
            AgentRunParams(
                agent: agent,
                session: start.givingID(agent.newSessionID()),
                cwd: folder.path(percentEncoded: false),
                environment: Self.environment(of: workspace, in: project),
                size: Self.backgroundSize,
                placement: AgentPlacement(agentID: UUID().uuidString.lowercased(), workspace: place),
                model: plan.model
            ),
            at: place,
            by: plan.device,
            on: engine
        )
        return Begun(agentID: agentID, folder: workspace.path, name: workspace.name)
    }

    private func startInScratch(
        on start: AgentStart,
        _ plan: AgentBeginnings.Plan,
        on engine: isolated some CreationsEngine
    ) async throws(AgentBeginnings.Stop) -> Begun {
        guard let agent = plan.agent, let folder = engine.adapters.scratch else {
            throw .host(.refused(.notOnThisMachine))
        }
        let rights = engine.macSettings?.scratchRights?[agent] ?? .manual
        let cwd = folder.path(percentEncoded: false)
        let agentID = try await run(
            AgentRunParams(
                agent: agent,
                session: start.givingID(agent.newSessionID()),
                cwd: cwd,
                environment: [:],
                size: Self.backgroundSize,
                placement: AgentPlacement(agentID: UUID().uuidString.lowercased(), workspace: nil),
                profile: .clean(permissionMode: rights),
                model: plan.model
            ),
            at: AgentWorkspace(project: "", folder: cwd),
            outside: .scratch,
            by: plan.device,
            on: engine
        )
        return Begun(agentID: agentID, folder: nil, name: nil)
    }

    private func goOn(
        withItem id: UUID,
        _ plan: AgentBeginnings.Plan,
        on engine: isolated some CreationsEngine
    ) async throws(AgentBeginnings.Stop) -> Begun {
        let session: AgentSession
        do throws(HostError) { session = try engine.inboxSession(ofItem: id) } catch { throw Self.stop(error) }
        let home = engine.adapters.scratch?.path(percentEncoded: false) ?? "/"
        var placement = AgentPlacement(agentID: UUID().uuidString.lowercased(), workspace: nil)
        placement.inboxItem = id
        let agentID = try await run(
            AgentRunParams(
                agent: session.agent,
                session: .resume(sessionID: session.id),
                cwd: home,
                environment: [:],
                size: Self.backgroundSize,
                placement: placement,
                profile: .automationSession(item: id)
            ),
            at: AgentWorkspace(project: "", folder: home),
            outside: .inboxItem(id),
            by: plan.device,
            on: engine
        )
        return Begun(agentID: agentID, folder: nil, name: nil)
    }

    private func run(
        _ params: AgentRunParams,
        at place: AgentWorkspace,
        outside: HostStartedAgent.Outside? = nil,
        by device: HostEngine.DeviceID?,
        on engine: isolated some CreationsEngine
    ) async throws(AgentBeginnings.Stop) -> String {
        let agentID = params.placement.agentID
        let session: TerminalSessionID?
        do {
            session = try await launch(params, while: { !engine.isRemoved(device) }, on: engine)
        } catch {
            engine.log.error("An agent a client began did not start", error: error)
            throw Self.stop(error as? HostError ?? .internal)
        }
        guard let session else { throw .host(.cancelled) }
        show(
            HostStartedAgent(
                agentID: agentID,
                agent: params.agent,
                workspace: place,
                session: session,
                sessionID: params.session.runningSession,
                requester: nil,
                outside: outside
            ),
            on: engine
        )
        return agentID
    }

    private static func stop(_ error: HostError) -> AgentBeginnings.Stop {
        switch error {
        case .notFound, .cancelled: .host(error)
        default: .refused(AgentBeginRefusal(.notStarted, ErrorText.of(error)))
        }
    }

    private static func environment(of workspace: ToolWorkspace, in project: ToolProject) -> [String: String] {
        guard !workspace.isMain else {
            return WorkspaceEnvironment.variables(ofAgentIn: nil, layout: project.layout)
        }
        guard workspace.isWorkspace else { return [:] }
        let group = workspace.group.map { group in
            WorkspaceEnvironment.Place.Group(
                root: project.root,
                projects: group.projectNames(in: (project.rootProjects ?? []).map(\.path))
            )
        }
        return WorkspaceEnvironment.variables(
            ofAgentIn: WorkspaceEnvironment.Place(folder: workspace.path, ports: workspace.ports, group: group),
            layout: project.layout
        )
    }
}
