import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// A machine where a project lives, as New workspace offers it.
package struct NewWorkspacePlace: Hashable, Sendable {
    package var machine: MachineSummary
    /// The project's folder there, with `~`.
    package var path: String
    /// The folder the machine's workspaces of the project go in, with `~`.
    package var workspacesFolder: String
    /// The setup command there, `nil` while the project has none on that machine.
    package var setup: String?
    /// Where the main branch is there, such as `a41c9e2, 1 behind origin/main`.
    package var mainNote: String?
    /// The branches there; `nil` while they are not known.
    package var branches: Set<String>?
    /// The agents that can start there; `nil` for this Mac, whose agents the form knows.
    package var agents: [AgentKind]?

    package init(
        machine: MachineSummary,
        path: String,
        workspacesFolder: String,
        setup: String? = nil,
        mainNote: String? = nil,
        branches: Set<String>? = nil,
        agents: [AgentKind]? = nil
    ) {
        self.machine = machine
        self.path = path
        self.workspacesFolder = workspacesFolder
        self.setup = setup
        self.mainNote = mainNote
        self.branches = branches
        self.agents = agents
    }
}

/// What New workspace asks of the machines.
package enum NewWorkspaceMachineAction: Hashable, Sendable {
    /// Add <project> to <server>…: New workspace goes on with that machine once it is there.
    case addTo(String)
    case connectServer
    /// Push the branch from the machine that has it, so the chosen one can fetch it.
    case push(branch: String, from: String)
    /// Create the workspace on the server chosen; one on this Mac goes to the project as before.
    case create(NewWorkspaceRequest, on: String)
}

/// The Machine row of New workspace: the machines where the project lives, the one chosen.
///
/// A project on one machine has no row: the machine is in the subtitle, as before servers.
@Observable
@MainActor
package final class NewWorkspaceMachines {
    package let project: String
    package var places: [NewWorkspacePlace]
    /// The name of the machine chosen.
    package private(set) var selected: String
    /// Servers the project is not on yet: Add <project> to <server>….
    package var addable: [String]
    /// The branches origin has, for Use origin/<branch>.
    package var originBranches: Set<String>
    @ObservationIgnored package let perform: (NewWorkspaceMachineAction) -> Void

    /// Creates the row of `project` on `places`, this Mac first.
    ///
    /// `selected` is the machine of the row picked in the sidebar, else the one the project's last workspace went
    /// on; an offline one, or one the project is not on, falls back to the first that answers.
    package init(
        project: String,
        places: [NewWorkspacePlace],
        selected: String?,
        addable: [String] = [],
        originBranches: Set<String> = [],
        perform: @escaping (NewWorkspaceMachineAction) -> Void = { _ in }
    ) {
        self.project = project
        self.places = places
        self.addable = addable
        self.originBranches = originBranches
        self.perform = perform
        let usable = places.filter(\.machine.health.isReachable)
        self.selected =
            selected.flatMap { name in usable.first { $0.machine.name == name }?.machine.name }
            ?? usable.first?.machine.name ?? places.first?.machine.name ?? ""
    }

    /// Whether the form shows the Machine row: the project lives on two machines or more.
    package var showsRow: Bool { places.count > 1 }

    /// The machine chosen.
    package var current: NewWorkspacePlace? {
        places.first { $0.machine.name == selected }
    }

    /// The subtitle after the form's title: the project, and its machine while there is no row.
    package var subtitle: String {
        guard !showsRow, let current else { return project }
        return "\(project) · \(current.machine.name)"
    }

    /// Chooses the machine named `name`; an offline machine cannot be chosen.
    package func select(_ name: String) {
        guard let place = places.first(where: { $0.machine.name == name }), place.machine.health.isReachable else {
            return
        }
        selected = name
    }

    /// The machine that has `branch` while the chosen one does not: the workspace cannot start from it there.
    package func onlyElsewhere(_ branch: String) -> String? {
        guard let current, let there = current.branches, !there.contains(branch) else { return nil }
        return places.first { $0.machine.name != selected && $0.branches?.contains(branch) == true }?.machine.name
    }

    /// `origin/<branch>` when origin has the branch, for the chosen machine to start from.
    package func originRef(of branch: String) -> String? {
        originBranches.contains(branch) ? "origin/\(branch)" : nil
    }
}

/// The places of projects on the machines, which the connection to servers keeps.
@MainActor
package protocol ProjectPlaces: AnyObject {
    /// The machines New workspace offers for `project`; `nil` keeps this Mac alone.
    func newWorkspaceMachines(for project: ProjectStore) -> NewWorkspaceMachines?
}
