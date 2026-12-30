import DrakkarModel
import DrakkarProtocol
import Foundation

extension WindowApplies {
    private typealias Begun = WorkspaceToolApplied.BegunInWindow

    private struct Refused: Error {
        let refusal: AgentBeginRefusal

        init(_ refusal: AgentBeginRefusal) {
            self.refusal = refusal
        }

        init(_ reason: AgentBeginRefusal.Reason, _ message: String) {
            refusal = AgentBeginRefusal(reason, message)
        }
    }

    func begin(_ begin: WorkspaceToolApply.BeginAgent, in app: any WindowAppliesApp) async -> Outcome {
        do throws(Refused) {
            return .agentBegun(try await begun(begin, in: app))
        } catch {
            return .agentNotBegun(error.refusal)
        }
    }

    private func begun(_ begin: WorkspaceToolApply.BeginAgent, in app: any WindowAppliesApp) async throws(Refused)
        -> Begun
    {
        switch begin.place {
        case .newWorkspace(let root, let name, let backlogTask):
            let project = try await project(at: root, in: app)
            let agent = begin.agent ?? project.mainAgent
            try await check(agent, for: begin, in: app)
            let task = TaskWorkspace(
                title: name,
                prompt: begin.text ?? name,
                backlogTask: backlogTask,
                agent: agent,
                model: begin.model,
                device: begin.device
            )
            return try await makeWorkspace(for: task, in: project)
        case .folder(let folder, let root):
            let project = try await project(at: root, in: app)
            let agent = begin.agent ?? project.mainAgent
            try await check(agent, for: begin, in: app)
            return try openTab(of: agent, in: folder, of: project, begin)
        case .scratch:
            let agent = begin.agent ?? app.scratch.mainAgent
            try await check(agent, for: begin, in: app)
            return try begun(await app.scratch.begin(agent, prompt: begin.text, model: begin.model))
        case .session(let session, let root):
            try await check(session.agent, for: begin, in: app)
            guard let root else {
                return try begun(
                    await app.scratch.goOn(withSession: session.id, title: session.title, model: begin.model)
                )
            }
            return try await goOn(with: session, in: try await project(at: root, in: app), model: begin.model)
        case .inboxItem(let id):
            return try await goOn(withItem: id, for: begin, in: app)
        }
    }

    private func check(
        _ agent: AgentKind,
        for begin: WorkspaceToolApply.BeginAgent,
        in app: any WindowAppliesApp
    ) async throws(Refused) {
        if case .unready = await app.agentPrograms.check(agent, .start) {
            throw Refused(.notReady(agent, on: .mac))
        }
        // Re-check after await: the device may have been removed meanwhile.
        guard !app.devices.isRemoved(begin.device) else {
            throw Refused(.notStarted, WorkspaceCommandRun.deviceRemoved)
        }
    }

    private func project(at root: URL, in app: any WindowAppliesApp) async throws(Refused) -> ProjectStore {
        let key = PathKey.normalized(root)
        let project = app.appWindows.project(at: root)
        await project?.tabState.untilOpened()
        // Re-check after await: the project may have closed.
        guard let project, !project.isClosed else {
            let known = app.knownProjects.all.first { PathKey.normalized($0.root) == key }
            let name = known?.name ?? root.lastPathComponent
            throw Self.closed(name)
        }
        return project
    }

    private static func closed(_ name: String) -> Refused {
        Refused(.projectClosed(name))
    }

    private func makeWorkspace(for task: TaskWorkspace, in project: ProjectStore) async throws(Refused) -> Begun {
        let call = CreationCall(count: 1) { [weak project] _, reason in
            project?.notice = .failure(title: "Workspace not created", detail: reason)
        }
        call.start(in: project) { project, observer in
            [await project.startTaskWorkspace(task, isUsersOwn: true) { observer.added(0, $0) }]
        }
        switch await call.report().first {
        case .added(let added)?:
            return Begun(
                agentID: nil,
                folder: added.path,
                name: added.name,
                waitsForSetup: added.waitsForApproval,
                groupID: added.groupID
            )
        case .finished(.success(let made))?:
            return Begun(
                agentID: nil,
                folder: made.workspace.path,
                name: made.name,
                waitsForSetup: made.stage == .waitingForSetupApproval
            )
        case .finished(.failure(let failure))?: throw Refused(.notStarted, failure.message)
        case nil: throw Refused(.notStarted, "The workspace was not created.")
        }
    }

    private func openTab(
        of agent: AgentKind,
        in folder: URL,
        of project: ProjectStore,
        _ begin: WorkspaceToolApply.BeginAgent
    ) throws(Refused) -> Begun {
        // Re-check after await: the project may have closed.
        guard !project.isClosed else { throw Self.closed(project.project.name) }
        let key = PathKey.normalized(folder)
        let listed = ([project.main] + project.copies).first { PathKey.normalized($0.path) == key }
        guard let workspace = listed, workspace.isMain || workspace.availability == .present else {
            throw Refused(.folderMissing, "The folder of \(listed?.name ?? folder.lastPathComponent) isn't there.")
        }
        let tab = project.tabState.addTab(
            in: workspace.path,
            kind: agent,
            start: begin.text.map { .request(prompt: $0) } ?? .new(),
            activating: false,
            model: begin.model
        )
        return Begun(
            agentID: tab.orderedPanes[0].agentID,
            folder: workspace.path,
            name: project.toolName(of: workspace)
        )
    }

    private func goOn(with session: SessionSummary, in project: ProjectStore, model: String?) async throws(Refused)
        -> Begun
    {
        let behind = SessionOpening(inFront: false, model: model)
        guard let pane = await project.reopen(session, as: .continuing, behind),
            let tab = project.tab(of: pane)
        else { throw Refused(.notStarted, "This chat can't go on: its folder isn't in \(project.project.name).") }
        let workspace = project.workspace(of: tab)
        return Begun(agentID: pane.agentID, folder: workspace.path, name: project.toolName(of: workspace))
    }

    private func begun(_ beginning: PaneBeginning) throws(Refused) -> Begun {
        switch beginning {
        case .begun(let pane): return Begun(agentID: pane.agentID, folder: nil, name: nil)
        case .refused(let refusal): throw Refused(refusal)
        }
    }

    private func goOn(
        withItem id: UUID,
        for begin: WorkspaceToolApply.BeginAgent,
        in app: any WindowAppliesApp
    ) async throws(Refused) -> Begun {
        if let agent = app.inbox.item(id)?.agent { try await check(agent, for: begin, in: app) }
        if let block = await app.inboxPanes.open(id, inFront: false) { throw Refused(.notStarted, block.reason) }
        guard let pane = app.inboxPanes.pane(ofItem: id) else {
            throw Refused(.notStarted, "This chat is being opened on your Mac. Try again in a moment.")
        }
        return Begun(agentID: pane.agentID, folder: nil, name: nil)
    }
}
