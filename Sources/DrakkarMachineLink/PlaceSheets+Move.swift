import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Move to <machine> as the window shows it: the machines a workspace can go to, and its sheet with what goes along,
/// as the machines tell it.
extension PlaceSheets {
    /// The machines `workspace` of the project of `store` can move to: the project's servers but the one it is on,
    /// a server without the project's place too (the move clones it first); none while there is no server.
    ///
    /// This Mac is no target yet: a session moved to it does not go on there until its agents start in the folder
    /// named after the workspace's id.
    package func moveTargets(of workspace: WorkspaceModel, in store: ProjectStore) -> [MoveTarget] {
        guard let app, let machines, let source = movable(workspace, in: store) else { return [] }
        let servers = machines.model.servers
        guard !servers.isEmpty else { return [] }
        var places: [String: String] = [:]
        for place in store.tabStore.placeGroup where place.isServerPlace {
            guard let name = app.machines.serverName(of: place.place.hostId) else { continue }
            places[name] = Self.shown(place.project.root, home: app.machines.reached[name]?.home)
        }
        return MoveTarget.targets(
            of: store.tabStore.project.name,
            from: machineName(of: source),
            machines: servers,
            places: places
        )
    }

    /// The Move sheet of `workspace` to the machine named `machine`: the one of the move under way when there is
    /// one; `nil` when the machine is not a server the project can move to.
    package func moveSheet(of workspace: WorkspaceModel, in store: ProjectStore, to machine: String)
        -> MoveWorkspaceModel?
    {
        if let running = moves[workspace.path] { return running.model }
        guard let app, let machines, let source = movable(workspace, in: store),
            machines.model.servers.contains(where: { $0.name == machine && $0.health.isReachable }),
            let id = app.machines.server(named: machine)?.hostId, let link = app.machines.link(of: machine)
        else { return nil }
        let tab = store.tabStore
        let target = HostID(rawValue: id)
        let from = machineName(of: source)
        var facts = MoveFacts(
            workspace: workspace.name,
            project: tab.project.name,
            from: from,
            to: machine,
            branch: workspace.branch ?? workspace.name
        )
        facts.agentWorking = source.agentWorks(in: workspace)
        let place = tab.placeStore(on: target)
        facts.needsPlace = place == nil
        facts.setup = place?.movedSetup
        let runner = WorkspaceMoveRunner(
            route: WorkspaceMoveRunner.Route(
                tab: tab,
                source: source,
                workspace: workspace,
                from: from,
                to: machine,
                target: target,
                targetClient: link.client,
                targetIsServer: true,
                sourceIsServer: source.isServerPlace
            ),
            places: self
        )
        let model = MoveWorkspaceModel(facts: facts, mover: runner)
        runner.model = model
        runner.ended = { [weak self] in self?.moves[workspace.path] = nil }
        let started = model.onClose
        model.onClose = { [weak self, weak runner] in
            started()
            // A sheet closed before the move started, or after it ended, holds nothing open.
            if runner?.holdsMove != true { self?.moves[workspace.path] = nil }
        }
        moves[workspace.path] = (model, runner)
        Task { [weak model] in
            guard let model else { return }
            await Self.measure(workspace, in: source, into: model)
        }
        return model
    }

    /// The sheet of the move of the workspace at `path` under way, for its row in the sidebar.
    package func runningMove(of path: URL) -> MoveWorkspaceModel? {
        moves[path]?.model
    }

    /// The store that lists `workspace` when it is one a move can take: a workspace of one repository.
    private func movable(_ workspace: WorkspaceModel, in store: ProjectStore) -> ProjectStore? {
        guard workspace.isWorkspace, workspace.groupID == nil else { return nil }
        return store.tabStore.storeListing(workspace.path)
    }

    private func machineName(of store: ProjectStore) -> String {
        guard store.isServerPlace, let name = app?.machines.serverName(of: store.place.hostId) else {
            return machines?.model.thisMac.name ?? "This Mac"
        }
        return name
    }

    /// Fills in what the machine of `workspace` tells of it: changes, commits, Copy files, sessions.
    private static func measure(_ workspace: WorkspaceModel, in store: ProjectStore, into model: MoveWorkspaceModel)
        async
    {
        let counts = await store.moveCounts(of: workspace)
        let copied: [String]
        do {
            copied = try await store.copiedFiles(of: workspace)
        } catch {
            // git did not tell which files the Copy list matches: the warning names the list's lines, which go.
            copied = store.workspaceSettings().copy
        }
        let sessions = await store.movingSessions(of: workspace)
        var facts = model.facts
        if let counts {
            facts.uncommitted = counts.changed
            facts.untracked = counts.untracked
            facts.commitsNotInOrigin = counts.notInOrigin
            facts.isPushed = counts.hasUpstream
        }
        facts.copyFiles = copied
        facts.claudeTabs = sessions.inTabs
        facts.inHistory = sessions.inHistory
        // Only the review shows them: the steps already under way keep theirs.
        guard model.stage == .review else { return }
        model.update(facts)
    }
}
