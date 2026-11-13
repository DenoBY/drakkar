import DrakkarState
import DrakkarUI
import Foundation
import Observation

/// Marks what the servers' places of the open projects list with their machine: the branch button and YOUR BRANCH
/// row of each place, its workspaces in the sidebar, its sessions in Sessions, the Backlog's tasks worked on there,
/// and the servers' Inbox items.
@MainActor
package final class PlaceMarks {
    private weak var app: AppStore?
    private weak var machines: ServerMachines?
    /// What the last pass marked, so a workspace gone loses its mark.
    private var marked: Set<MarkedThing> = []

    package init(app: AppStore, machines: ServerMachines) {
        self.app = app
        self.machines = machines
    }

    /// Marks the places now, and again whenever their lists change.
    package func start() {
        let (wanted, projects, places, loading) = withObservationTracking {
            (collect(), collectProjects(), collectPlaces(), collectLoading())
        } onChange: {
            Task { @MainActor [weak self] in self?.start() }
        }
        if let marks = machines?.marks {
            if marks.loading != loading.lists { marks.loading = loading.lists }
            if marks.loadingSessions != loading.sessions { marks.loadingSessions = loading.sessions }
        }
        apply(wanted)
        machines?.projects = projects
        machines?.knownPlaces = places
        if let model = machines?.model {
            let serverOnly = collectServerOnly()
            if model.serverOnly != serverOnly { model.serverOnly = serverOnly }
        }
    }

    /// The servers' places of every project Welcome knows, by its root: the server's name and the folder there, `~`
    /// for its home; a project that lives only on servers has its root's among them.
    private func collectPlaces() -> [URL: [ServerPlaceName]] {
        guard let app else { return [:] }
        var places: [URL: [ServerPlaceName]] = [:]
        let thisMac = app.machines.thisMac.id
        for project in app.knownProjects {
            let onServers = project.allPlaces(thisMac: thisMac).filter { $0.hostId != thisMac }
            let named = onServers.compactMap { place -> ServerPlaceName? in
                guard let name = app.machines.serverName(of: place.hostId) else { return nil }
                let home = app.machines.reached[name]?.home.path(percentEncoded: false)
                return ServerPlaceName(
                    server: name,
                    path: Self.shown(place.path.path(percentEncoded: false), home: home)
                )
            }
            if !named.isEmpty { places[project.root.standardizedFileURL] = named }
        }
        return places
    }

    /// The places of every project Welcome knows on each server, by its name, as Settings › Machines lists them: the
    /// project's name, its folder there as the server spells it, `~` for its home, and its workspaces while the project
    /// is open; the open ones first, each part by name.
    private func collectProjects() -> [String: [MachineProject]] {
        guard let app else { return [:] }
        var projects: [String: [MachineProject]] = [:]
        // This Mac's: the projects Welcome lists with a folder here, which its panel counts.
        if let mac = machines?.model.thisMac.name {
            projects[mac] = app.knownProjects.filter { !$0.livesOnServers }.map { known in
                MachineProject(name: known.name, path: known.root.path(percentEncoded: false), workspaces: nil)
            }
        }
        let thisMac = app.machines.thisMac.id
        for known in app.knownProjects {
            let open = app.project(at: known.root)
            for place in known.allPlaces(thisMac: thisMac) where place.hostId != thisMac {
                guard let name = app.machines.serverName(of: place.hostId) else { continue }
                let home = app.machines.reached[name]?.home.path(percentEncoded: false)
                // The window reads the workspaces of an open project's place once its server answered.
                let store = open?.placeGroup.first { $0.place == place }
                projects[name, default: []].append(
                    MachineProject(
                        name: known.name,
                        path: Self.shown(place.path.path(percentEncoded: false), home: home),
                        workspaces: open.map { _ in store?.workspaces.count { !$0.isMain } ?? 0 },
                        // The root of a project that lives only on servers is not removed from its server.
                        root: known.rootHost == place.hostId ? nil : known.root
                    )
                )
            }
        }
        return projects.mapValues { list in
            list.sorted { ($0.isOpen ? 0 : 1, $0.name) < ($1.isOpen ? 0 : 1, $1.name) }
        }
    }

    /// What servers that answer still send: the places whose sessions are on their way, and the servers whose Inbox
    /// items are, by the list that shows them.
    private func collectLoading() -> (sessions: Set<MarkedThing>, lists: [MachineFilterKey: Set<String>]) {
        guard let app else { return ([], [:]) }
        var sessions: Set<MarkedThing> = []
        for store in app.placeStores where !store.sessionsListed {
            guard let name = app.machines.serverName(of: store.place.hostId), app.machines.reached[name] != nil
            else { continue }
            sessions.insert(.branch(store.project.root.path))
        }
        let inbox = Set(app.inbox.loadingServers.compactMap(app.machines.serverName(of:)))
        return (sessions, inbox.isEmpty ? [:] : [.inbox: inbox])
    }

    /// The projects Welcome knows that live only on servers, by their root: their names and their root's server.
    private func collectServerOnly() -> [URL: ServerOnlyProject] {
        guard let app else { return [:] }
        var found: [URL: ServerOnlyProject] = [:]
        for project in app.knownProjects {
            guard let host = project.rootHost, let name = app.machines.serverName(of: host) else { continue }
            found[project.root.standardizedFileURL] = ServerOnlyProject(name: project.name, machine: name)
        }
        return found
    }

    /// `path` with `~` for `home`, as a server's folders are shown.
    static func shown(_ path: String, home: String?) -> String {
        guard var home, !home.isEmpty else { return path }
        if home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The machine of everything the places list, by name.
    private func collect() -> [MarkedThing: String] {
        guard let app else { return [:] }
        var things: [MarkedThing: String] = [:]
        for store in app.placeStores {
            guard let name = app.machines.serverName(of: store.place.hostId) else { continue }
            for thing in Self.things(of: store) { things[thing] = name }
        }
        for (id, host) in app.inbox.itemMachines {
            if let name = app.machines.serverName(of: host) { things[.inboxItem(id.uuidString)] = name }
        }
        // A task goes by the machine of its workspace or agent, which its link names on that machine.
        for project in app.projects {
            guard let backlog = project.rootBacklog else { continue }
            for task in backlog.tasks where task.link != nil {
                guard let place = project.backlogPlace(of: task),
                    let name = app.machines.serverName(of: place.place.hostId)
                else { continue }
                things[.backlogTask(task.number, root: backlog.root)] = name
            }
        }
        return things
    }

    /// What the store of a server's place lists: its branch button and YOUR BRANCH row, its workspaces, its sessions.
    private static func things(of store: ProjectStore) -> [MarkedThing] {
        [.branch(store.project.root.path)] + store.workspaces.map { .workspace($0.path.path) }
            + (store.listedSessions ?? []).map { .session($0.id) }
    }

    private func apply(_ wanted: [MarkedThing: String]) {
        guard let machines else { return }
        let marks = machines.marks
        for thing in marked where wanted[thing] == nil {
            marks.places[thing] = nil
            if case .workspace(let path) = thing { marks.links[path] = nil }
        }
        for (thing, name) in wanted where marks.places[thing] != name { marks.places[thing] = name }
        marked = Set(wanted.keys)
        // The links of the workspaces follow their machines' states.
        machines.refresh()
    }
}
