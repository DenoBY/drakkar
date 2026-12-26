import DrakkarModel
import DrakkarState
import Foundation

/// The Machine row of New workspace: the machines of the project's places, the one the dialog opened on chosen, Add
/// to for the servers without a place.
extension PlaceSheets: ProjectPlaces {
    /// The machines New workspace offers for `project`; `nil` while the project lives on this Mac alone and no server
    /// could take it.
    package func newWorkspaceMachines(for project: ProjectStore) -> NewWorkspaceMachines? {
        guard let app, let machines else { return nil }
        let model = machines.model
        let group = project.placeGroup
        let places: [NewWorkspacePlace] = group.compactMap { store in
            let summary: MachineSummary? =
                store.isServerPlace
                ? app.machines.serverName(of: store.place.hostId).flatMap(model.machine(named:)) : model.thisMac
            guard let summary else { return nil }
            return NewWorkspacePlace(
                machine: summary,
                path: store.project.root.path(percentEncoded: false),
                workspacesFolder: store.workspacesFolder.path(percentEncoded: false),
                branches: store.gitState.localBranches,
                agents: store.isServerPlace ? store.agentChoices : nil
            )
        }
        let taken = Set(places.map(\.machine.name))
        let addable = model.servers.map(\.name).filter { !taken.contains($0) }
        guard places.count > 1 || !addable.isEmpty else { return nil }
        let root = project.tabStore.project.root
        let chosen = name(of: chosenHost(for: project, projectAt: root, in: app), in: app, model: model)
        return NewWorkspaceMachines(
            project: project.project.name,
            places: places,
            selected: chosen,
            addable: addable
        ) { [weak self, weak project] action in
            guard let self, let project else { return }
            self.perform(action, for: project, projectAt: root)
        }
    }

    /// The machine New workspace opens on: that of the place the window shows, unless the window names none (its
    /// Backlog, or no tab open), then the one a workspace of the project was last created on.
    private func chosenHost(for project: ProjectStore, projectAt root: URL, in app: AppStore) -> HostID {
        let shown = project.tabStore.shownStore
        let namesNone =
            shown.viewState.mode == .backlog || (shown.activeTab == nil && project.tabStore.places.shown == nil)
        if namesNone, let last = app.knownProjects.knownProject(at: root)?.lastWorkspaceHost,
            project.placeGroup.contains(where: { $0.place.hostId == last })
        {
            return last
        }
        return project.place.hostId
    }

    /// The name the Machine row gives the machine `host`.
    private func name(of host: HostID, in app: AppStore, model: MachinesModel) -> String? {
        host == app.machines.thisMac.id ? model.thisMac.name : app.machines.serverName(of: host)
    }

    /// Runs what the Machine row asked for.
    private func perform(_ action: NewWorkspaceMachineAction, for project: ProjectStore, projectAt root: URL) {
        switch action {
        case .create(let request, let machine):
            guard let store = store(on: machine, of: project) else { return }
            store.showPlace(store)
            app?.knownProjects.noteWorkspaceCreated(on: store.place.hostId, inProjectAt: root)
            Task { await store.creations.newWorkspace(request) }
        case .addTo(let server):
            addTo(projectAt: root, on: server)
        case .connectServer:
            machines?.perform(.connectServer)
        case .push(let branch, let from):
            // The Push window of the machine that has the branch: of its workspace on that branch, else of its main.
            guard let store = store(on: from, of: project) else { return }
            store.showPlace(store)
            let workspace = ([store.main] + store.workspaces).first { $0.branch == branch }
            windows?.openPush(of: store, workspace: workspace)
        }
    }

    /// The store of the place of `project` on the machine named `machine`.
    private func store(on machine: String, of project: ProjectStore) -> ProjectStore? {
        guard let app, let model = machines?.model else { return nil }
        return project.placeGroup.first { store in
            store.isServerPlace
                ? app.machines.serverName(of: store.place.hostId) == machine : machine == model.thisMac.name
        }
    }
}
