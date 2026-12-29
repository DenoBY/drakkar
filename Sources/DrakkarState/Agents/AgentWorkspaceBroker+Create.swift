import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `create_workspaces`, which this Mac's host answers: the window makes the children the host decided on as it
    /// makes its agents', each with its "creating…" row, its setup and its agent in a background tab, and reports once
    /// each one's worktree is added or its creation failed; the host words the answer, and the window offers to set up
    /// a project never set up the answer names.
    ///
    /// The creations go on after the answer. A lost answer of the host before the children are started makes
    /// nothing; a lost report is sent once more under the same id.
    func createWorkspaces(_ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let tool = DrakkarMCPTools.createWorkspaces
        guard let app, let found = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        await app.services.preferences?.flush()
        await app.groupRecords.flush()
        for store in [found.project] + found.project.members { await store.services.workspaceRuns.saved() }
        let unavailable = await unavailableAgent(namedIn: arguments, besides: found.agent, app: app)
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard let info = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        let asked = await app.runInHost(
            tool,
            arguments: arguments,
            agentID: agentID,
            context: .pane(
                .creation(
                    Self.creationFacts(of: arguments, settings: app.settings, unavailable: unavailable),
                    rows: app.workspaceRowsFacts(of: info.project)
                )
            )
        )
        let answer: AgentToolAnswer
        switch asked {
        case .success(let got): answer = got
        case .failure(let error):
            return .error(AppStore.hostToolFailure(tool, error, check: DrakkarMCPTools.listWorkspaces))
        }
        guard case .createChildren(let create)? = answer.apply else {
            showNotSetUp(answer.change, in: info.project, agent: info.agent)
            return answer.result
        }
        let children = await make(create, for: info, agentID: agentID)
        let reported = await app.reportAppliedAnswer(
            WorkspaceToolApplied(id: create.id, outcome: .children(children)),
            of: tool,
            arguments: arguments,
            agentID: agentID,
            rows: app.workspaceRowsFacts(of: info.project)
        )
        switch reported {
        case .success(let answer):
            showNotSetUp(answer.change, in: info.project, agent: info.agent)
            return answer.result
        case .failure(let error):
            return .error(AppStore.hostToolFailure(tool, error, check: DrakkarMCPTools.listWorkspaces))
        }
    }

    /// What the window tells this Mac's host of a `create_workspaces` call: the user's Settings, and the name it makes
    /// of each task.
    private static func creationFacts(
        of arguments: [String: JSONValue],
        settings: Settings,
        unavailable: CreationToolFacts.UnavailableAgent?
    ) -> CreationToolFacts {
        let names = arguments["tasks"]?.arrayValue?.map { task in
            ChildWorkspaceNaming.name(task["name"]?.stringValue ?? "", task: task["task"]?.stringValue ?? "")
        }
        return CreationToolFacts(
            canCreate: settings.agentsCanCreateWorkspaces,
            branchTypes: settings.branchTypes,
            names: names ?? [],
            unavailable: unavailable
        )
    }

    private func unavailableAgent(
        namedIn arguments: [String: JSONValue],
        besides caller: AgentKind,
        app: any AgentWorkspaceApp
    ) async -> CreationToolFacts.UnavailableAgent? {
        let named = WorkspaceTaskArguments.agents(namedIn: arguments)
        for agent in AgentKind.agents where agent != caller && named.contains(agent) {
            if let reason = await app.unavailable(agent) {
                return CreationToolFacts.UnavailableAgent(agent: agent, reason: reason)
            }
        }
        return nil
    }

    /// Makes the children `create` names of the caller's workspace, and tells how each got on once its worktree is
    /// added or its creation ended; the creations go on after that.
    private func make(_ create: WorkspaceToolApply.CreateChildren, for info: AgentInfo, agentID: String) async
        -> [WorkspaceToolApplied.MadeChild]
    {
        // The workspace the host decided for may have gone, or the agent moved, since.
        guard PathKey.normalized(info.workspace.path) == create.parent else {
            return create.children.map { _ in .failed(ChildWorkspaceFailure.parentGone.message) }
        }
        let call = CreationCall(count: create.children.count) { [weak self] folder, reason in
            self?.tellFailedLate(folder, reason, apply: create.id, agentID: agentID)
        }
        // A shell's pane may call the tools too: its children start the main one.
        let agent = info.agent.isAgent ? info.agent : info.project.mainAgent
        // Kept in the markers: the caller waits for its children once its turn is over.
        let (parent, asker) = (info.workspace, info.tab)
        let requests = create.children.map { Self.request(from: $0, agent: $0.agent ?? agent) }
        let requester = AgentRequester(pane: agentID, session: info.pane.sessionID)
        call.start(in: info.project) { project, observer in
            await project.creations.newChildWorkspaces(
                parent: parent,
                requests: requests,
                checksAgentSetting: false,
                asker: asker,
                requester: requester,
                observer: observer
            )
        }
        return await call.report().map { reported($0, caller: info.project) }
    }

    /// Tells this Mac's host that the creation of the child at `folder`, reported added under `apply`, failed later.
    ///
    /// The same call again answers it with `reason`; one lost leaves that call saying the child was removed.
    private func tellFailedLate(_ folder: URL, _ reason: String, apply: UUID, agentID: String) {
        guard let app else { return }
        let failed = WorkspaceToolApplied(id: apply, outcome: .childFailed(path: folder, reason: reason))
        Task {
            let tool = DrakkarMCPTools.createWorkspaces
            _ = await app.runInHost(tool, arguments: [:], agentID: agentID, context: .applied(failed, rows: nil))
        }
    }

    /// One child as the window reports it to the host.
    private func reported(_ state: CreationCall.State, caller: ProjectStore) -> WorkspaceToolApplied.MadeChild {
        switch state {
        case .added(let added):
            return .added(
                WorkspaceToolApplied.AddedChild(
                    name: added.name,
                    branch: added.branch,
                    path: added.path,
                    waits: added.waitsForApproval,
                    project: added.project === caller ? nil : added.project.project.name
                )
            )
        case .finished(.failure(let failure)):
            return .failed(failure.message)
        case .finished(.success(let child)):
            // By path: a refresh may list the child with a new model.
            let key = PathKey.normalized(child.workspace.path)
            let listed = app?.allStores.lazy.compactMap { store in
                store.workspaces.first { PathKey.normalized($0.path) == key }.map { (store: store, workspace: $0) }
            }.first
            return .added(
                WorkspaceToolApplied.AddedChild(
                    name: listed.map { $0.store.toolName(of: $0.workspace) } ?? child.name,
                    branch: child.branch,
                    path: child.workspace.path,
                    waits: child.stage == .waitingForSetupApproval,
                    project: listed.flatMap { $0.store === caller ? nil : $0.store.project.name }
                )
            )
        }
    }

    /// Offers to set up each project never set up whose new workspaces the host's answer names, in the window of
    /// `window`.
    private func showNotSetUp(_ change: WorkspaceToolChange?, in window: ProjectStore, agent: AgentKind) {
        guard case .notSetUp(let projects)? = change, let app else { return }
        for item in projects {
            let store =
                PathKey.normalized(item.project) == PathKey.normalized(window.project.root)
                ? window : window.projectStore(at: item.project)
            guard let store else { continue }
            app.toolNotices.showNotSetUp(store, in: window, agent: agent, made: item.made, notCopied: item.notCopied)
        }
    }

    private static func request(from task: WorkspaceTaskArguments, agent: AgentKind) -> ChildWorkspaceRequest {
        ChildWorkspaceRequest(
            task: task.task,
            name: task.name,
            type: task.type,
            base: base(task.base),
            projects: task.projects.map { ChildWorkspaceProject(name: $0.name, base: base($0.base)) },
            backlogTask: task.backlogTask,
            agent: agent,
            model: task.model
        )
    }

    private static func base(_ base: WorkspaceTaskArguments.Base) -> ChildWorkspaceBase {
        switch base {
        case .parent: .parent
        case .main: .main
        case .ref(let ref): .ref(ref)
        }
    }
}
