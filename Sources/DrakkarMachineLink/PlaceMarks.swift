import DrakkarState
import DrakkarUI
import Foundation
import Observation

/// Marks what the servers' places of the open projects list with their machine: the branch button and YOUR BRANCH
/// row of each place, and its workspaces in the sidebar.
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
        let wanted = withObservationTracking {
            collect()
        } onChange: {
            Task { @MainActor [weak self] in self?.start() }
        }
        apply(wanted)
    }

    /// The machine of everything the places list, by name.
    private func collect() -> [MarkedThing: String] {
        guard let app else { return [:] }
        var things: [MarkedThing: String] = [:]
        for store in app.placeStores {
            guard let name = app.machines.serverName(of: store.place.hostId) else { continue }
            things[.branch(store.project.root.path)] = name
            for workspace in store.workspaces { things[.workspace(workspace.path.path)] = name }
        }
        return things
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
