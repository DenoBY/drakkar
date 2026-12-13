import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Move to <machine> as the window shows it: the machines a workspace can go to, and its sheet with what goes along,
/// as the machines tell it.
extension PlaceSheets {
    /// How often the sheet reads the target's free room again while it lacks it: freed room lifts the blocker.
    static let roomRecheck: Duration = .seconds(5)

    /// The machines `workspace` of the project of `store` can move to: the project's other machines, this Mac first
    /// for a workspace of a server, a server without the project's place too (the move clones it first); none while
    /// there is no server.
    package func moveTargets(of workspace: WorkspaceModel, in store: ProjectStore) -> [MoveTarget] {
        guard let app, let machines, let source = movable(workspace, in: store) else { return [] }
        let servers = machines.model.servers
        guard !servers.isEmpty else { return [] }
        var places: [String: String] = [:]
        for place in store.tabStore.placeGroup {
            if place.isServerPlace {
                guard let name = app.machines.serverName(of: place.place.hostId) else { continue }
                places[name] = Self.shown(place.project.root, home: app.machines.reached[name]?.home)
            } else {
                places[machines.model.thisMac.name] = Self.shown(
                    place.project.root,
                    home: FileManager.default.homeDirectoryForCurrentUser
                )
            }
        }
        return MoveTarget.targets(
            of: store.tabStore.project.name,
            from: machineName(of: source),
            // A project that lives only on servers has no place here to take a workspace.
            machines: (store.tabStore.project.livesOnServers ? [] : [machines.model.thisMac]) + servers,
            places: places
        )
    }

    /// The Move sheet of `workspace` to the machine named `machine`: the one of the move under way when there is
    /// one; `nil` when the machine is not one the project can move to now.
    package func moveSheet(of workspace: WorkspaceModel, in store: ProjectStore, to machine: String)
        -> MoveWorkspaceModel?
    {
        if let running = moves[workspace.path] { return running.model }
        guard let app, let machines, let source = movable(workspace, in: store),
            let (target, client) = Self.machine(named: machine, in: app, machines: machines)
        else { return nil }
        let tab = store.tabStore
        let from = machineName(of: source)
        guard from != machine else { return nil }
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
                project: tab.project,
                sourceClient: source.placeClient ?? client,
                from: from,
                to: machine,
                target: target,
                targetClient: client,
                targetIsServer: target != app.machines.thisMac.id,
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
        Task { [weak model, weak runner] in
            guard let model, let runner else { return }
            await Self.measure(workspace, in: source, into: model)
            await runner.checkRoom()
        }
        runner.startSignInCheck()
        return model
    }

    /// The sheet of the move of the workspace at `path` under way, for its row in the sidebar.
    package func runningMove(of path: URL) -> MoveWorkspaceModel? {
        moves[path]?.model
    }

    /// The ids of the moves the window runs, which the cleanup of the machines' journals leaves alone.
    var runningMoveIDs: Set<UUID> {
        Set(moves.values.compactMap { $0.runner.holdsMove ? $0.runner.id : nil })
    }

    /// This Mac or a server that answers, with its host's client; `nil` for any other.
    private static func machine(named name: String, in app: AppStore, machines: ServerMachines)
        -> (HostID, HostClient)?
    {
        if name == machines.model.thisMac.name { return (app.machines.thisMac.id, app.machines.thisMac.client) }
        guard machines.model.servers.contains(where: { $0.name == name && $0.health.isReachable }),
            let id = app.machines.server(named: name)?.hostId, let link = app.machines.link(of: name)
        else { return nil }
        return (HostID(rawValue: id), link.client)
    }

    /// The store that lists `workspace` when it is one a move can take: a workspace of one repository.
    private func movable(_ workspace: WorkspaceModel, in store: ProjectStore) -> ProjectStore? {
        guard workspace.isWorkspace, workspace.groupID == nil else { return nil }
        return store.tabStore.storeListing(workspace.path)
    }

    func machineName(of store: ProjectStore) -> String {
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
