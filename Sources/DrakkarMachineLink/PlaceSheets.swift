import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation

/// What the places' sheets open in the windows.
@MainActor
package protocol PlaceWindows: AnyObject {
    /// Settings comes forward on Machines.
    func openMachinesSettings()
    /// The Push window of `workspace` of `project`, or of its main checkout for `nil`.
    func openPush(of project: ProjectStore, workspace: WorkspaceModel?)
    /// The host's log on `server` in a window of its own.
    ///
    /// - Returns: False while the server does not answer.
    func openHostLog(on server: String) -> Bool
    /// A shell in the home of `server` in a window of its own.
    ///
    /// - Returns: False while the server does not answer.
    func openHostShell(on server: String) -> Bool
}

/// Add <project> to <server> as the window shows it: the sheet over the hosts of this Mac and the server, the place
/// kept with the project once the server has it.
@MainActor
package final class PlaceSheets {
    private(set) weak var app: AppStore?
    private(set) weak var machines: ServerMachines?
    /// The sheet up and the adder filling it: the sheet holds the adder, the adder the sheet weakly.
    var open: (model: AddToMachineModel, adder: PlaceAdder)?
    /// The projects the setup last offered, by the name it showed: two projects of one name are offered once.
    private var offered: [String: URL] = [:]
    /// The windows, which open the Push window of a branch New workspace asks to push first.
    package weak var windows: (any PlaceWindows)?
    /// The Move sheets open or under way, by the workspace's folder: a move goes on with its sheet closed, and its
    /// row in the sidebar opens the sheet again.
    var moves: [URL: (model: MoveWorkspaceModel, runner: WorkspaceMoveRunner)] = [:]
    /// The window the user works in, as the notices name it: Settings or Welcome in front, `nil` for a project's.
    let frontNoticeWindow: () -> NoticeWindow?

    static let log = DrakkarLog(.machines)

    /// - Parameters:
    ///   - app: The app's store.
    ///   - frontNoticeWindow: The window the user works in, as the notices name it: Settings or Welcome in front, `nil`
    ///     for a project's.
    package init(app: AppStore, frontNoticeWindow: @escaping () -> NoticeWindow?) {
        self.app = app
        self.frontNoticeWindow = frontNoticeWindow
        // A move this window runs is in the journals of both machines until it ends: the cleanup leaves it alone.
        app.moveCleanup.exclusions = self
    }

    /// Takes the setup's last step, Add <project>…, and the places' actions of Settings › Machines from `machines`,
    /// whose cards show the sheet.
    package func attach(to machines: ServerMachines) {
        self.machines = machines
        machines.places = self
    }

    /// The setup put the agent on the server named `server`: its panes that did not start for want of it start again.
    func agentInstalled(on server: String) {
        guard let app, let hostId = app.machines.server(named: server)?.hostId else { return }
        app.startAgentsThatLackedTheirProgram(on: HostID(rawValue: hostId))
    }

    /// Logs of Settings › Machines: a tab `Drakkar log · <server>` on the server named `server` that follows the
    /// host's log, in the place there of the project shown, else of the first open project with one, whose window comes
    /// to the front; without one, a window of its own (``PlaceWindows/openHostLog(on:)``).
    ///
    /// - Returns: False while the server does not answer.
    func openLogs(on server: String) -> Bool {
        guard let app, let hostId = app.machines.server(named: server)?.hostId,
            let program = app.machines.reached[server].flatMap({ HostLogPanes.followLog(on: $0) })
        else { return false }
        let places = app.placeStores.filter { $0.place.hostId == HostID(rawValue: hostId) }
        let shown = Set(app.windows.compactMap(\.selectedProject).map(ObjectIdentifier.init))
        guard let place = places.first(where: { shown.contains(ObjectIdentifier($0.tabStore)) }) ?? places.first
        else { return windows?.openHostLog(on: server) ?? false }
        let tab = place.tabStore
        tab.showPlace(place)
        app.select(tab)
        place.openServerProgram(program, title: HostLogPanes.title(of: server))
        return true
    }

    /// Open terminal on <machine> of a move: a shell on the machine named `machine`.
    ///
    /// It opens in the main checkout of the place there of the project at `root`, else of the project shown, else of
    /// the first open one; on a server without an open place, in a window of its own in its home
    /// (``PlaceWindows/openHostShell(on:)``). The window holding it comes to the front.
    ///
    /// - Returns: False when nothing opened: the server does not answer, or this Mac has no open project.
    @discardableResult
    package func openShell(on machine: String, project root: URL?) -> Bool {
        guard let app else { return false }
        let stores: [ProjectStore]
        if let server = app.machines.server(named: machine) {
            // A server not seen yet has no place of a project: only its own window.
            guard let hostId = server.hostId else { return windows?.openHostShell(on: machine) ?? false }
            stores = app.placeStores.filter { $0.place.hostId == HostID(rawValue: hostId) }
        } else {
            stores = app.projects
        }
        let shown = Set(app.windows.compactMap(\.selectedProject).map(ObjectIdentifier.init))
        let store =
            stores.first { root != nil && $0.project.root.standardizedFileURL == root?.standardizedFileURL }
            ?? stores.first { shown.contains(ObjectIdentifier($0.tabStore)) } ?? stores.first
        guard let store, let main = store.workspaces.first(where: \.isMain) else {
            guard app.machines.server(named: machine) != nil else { return false }
            return windows?.openHostShell(on: machine) ?? false
        }
        let tab = store.tabStore
        tab.showPlace(store)
        app.select(tab)
        store.openShell(in: main)
        return true
    }

    /// Shows Add <project> to <server> for the project the setup offered as `name`.
    func addTo(offered name: String, on server: String) {
        guard let root = offered[name] else {
            Self.log.error("Add to: the setup offered no project", detail: name)
            return
        }
        addTo(projectAt: root, on: server)
    }

    /// Shows Add <project> to <server> for the project at `root` on this Mac.
    package func addTo(projectAt root: URL, on server: String) {
        guard let app, let target = target(root, on: server, in: app) else { return }
        let answers = ServerAnswerWait(store: app.machines, machines: machines)
        let actions = actions(ofProjectAt: root, on: target.server)
        // `app` is held for the work, while the sheet's action holds it weakly.
        Task { [weak self, app] in
            let sheet = await PlaceAdder.sheet(
                for: target,
                answers: answers,
                actions: actions,
                activities: app.activities
            ) { [weak app] place in
                app?.addPlace(place, toProjectAt: root)
            }
            guard let self, let (model, adder) = sheet else {
                Self.log.error("Add to: this Mac's host did not read", detail: root.path(percentEncoded: false))
                return
            }
            open = (model, adder)
            _ = machines?.kit.show(.addTo(model))
            let close = model.onClose
            model.onClose = { [weak self] in
                close()
                self?.open = nil
            }
        }
    }

    /// The project at `root` and the server named `server`; `nil` while the server has not answered once.
    private func target(_ root: URL, on server: String, in app: AppStore) -> PlaceAdder.Target? {
        guard let link = app.machines.link(of: server), let hostId = app.machines.server(named: server)?.hostId else {
            Self.log.error("Add to: the server has not answered yet", detail: server)
            return nil
        }
        return PlaceAdder.Target(
            root: root,
            project: app.projectId(ofProjectAt: root),
            name: app.knownProject(at: root)?.name ?? root.lastPathComponent,
            server: server,
            hostId: HostID(rawValue: hostId),
            client: link.client,
            thisMac: app.machines.thisMac.client
        )
    }

    /// The projects of this Mac the setup offers to put on a server first, one of each name.
    ///
    /// Those whose own folder has an origin, as Add to clones it. A folder of several repositories that is no
    /// repository itself is not one: Add to cannot place it yet.
    ///
    /// - Parameter projects: This Mac's projects with their origins, in the order to offer them, as
    ///   `AppStore.projectsWithOrigins()` gives them.
    /// - Returns: The choices of First project.
    package func setupChoices(of projects: [ProjectOrigins]) -> [SetupProjectChoice] {
        var choices: [SetupProjectChoice] = []
        var offered: [String: URL] = [:]
        for known in projects where offered[known.project.name] == nil {
            guard let origin = known.origin else { continue }
            let project = known.project
            offered[project.name] = project.root
            let path = "~/projects/\(project.root.lastPathComponent)"
            choices.append(
                SetupProjectChoice(
                    name: project.name,
                    origin: PlaceAdder.shown(origin: origin),
                    note: "Clone from origin into \(path). Its Backlog and shared settings come along."
                )
            )
        }
        self.offered = offered
        return choices
    }
}

extension PlaceSheets: MoveCleanupExclusions {}
