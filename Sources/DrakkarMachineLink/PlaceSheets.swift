import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation
import os

/// Add <project> to <server> as the window shows it: the sheet over the hosts of this Mac and the server, the place
/// kept with the project once the server has it.
@MainActor
package final class PlaceSheets {
    private weak var app: AppStore?
    private let machines: ServerMachines
    /// The sheet up and the adder filling it: they hold each other weakly.
    private var open: (model: AddToMachineModel, adder: PlaceAdder)?

    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// Takes the setup's last step, Add <project>…, from `machines`.
    package init(app: AppStore, machines: ServerMachines) {
        self.app = app
        self.machines = machines
        machines.onAddProject = { [weak self] server, project in self?.addTo(projectNamed: project, on: server) }
    }

    /// Shows Add <project> to <server> for the project of Welcome named `name`.
    package func addTo(projectNamed name: String, on server: String) {
        guard let project = app?.knownProjects.first(where: { $0.name == name }) else {
            Self.log.error("Add to: no project \(name, privacy: .private)")
            return
        }
        addTo(projectAt: project.root, on: server)
    }

    /// Shows Add <project> to <server> for the project at `root` on this Mac.
    package func addTo(projectAt root: URL, on server: String) {
        guard let app, let target = target(root, on: server, in: app) else { return }
        Task { [weak self] in
            let sheet = await PlaceAdder.sheet(for: target) { [weak app] place in
                app?.addPlace(place, toProjectAt: root)
            }
            guard let self, let (model, adder) = sheet else {
                Self.log.error(
                    "Add to: this Mac's host did not read \(root.path(percentEncoded: false), privacy: .private)"
                )
                return
            }
            open = (model, adder)
            let card = MachineSheets.card(of: model)
            let close = model.onClose
            model.onClose = { [weak self] in
                close()
                self?.open = nil
            }
            machines.kit.show(card)
        }
    }

    /// The project at `root` and the server named `server`; `nil` while the server has not answered once.
    private func target(_ root: URL, on server: String, in app: AppStore) -> PlaceAdder.Target? {
        guard let link = app.machines.link(of: server), let hostId = app.machines.server(named: server)?.hostId else {
            Self.log.error("Add to: \(server, privacy: .public) has not answered yet")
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

    /// The projects of this Mac the setup offers to put on a server first: those with an origin, the last opened first.
    package static func setupChoices(of app: AppStore) async -> [SetupProjectChoice] {
        var choices: [SetupProjectChoice] = []
        let places = HostPlaces(client: app.machines.thisMac.client)
        for project in app.knownProjects.lastOpenedFirst {
            guard let origin = try? await places.info(project.root.path(percentEncoded: false)).repository?.origin
            else { continue }
            let path = "~/projects/\(project.root.lastPathComponent)"
            choices.append(
                SetupProjectChoice(
                    name: project.name,
                    origin: PlaceAdder.shown(origin: origin),
                    note: "Clone from origin into \(path). Its Backlog and shared settings come along."
                )
            )
        }
        return choices
    }
}
