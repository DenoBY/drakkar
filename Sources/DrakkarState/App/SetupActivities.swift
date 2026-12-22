import DrakkarModel
import Foundation
import Observation

/// What the setups' activities need from the app: the stores whose setups run.
@MainActor
protocol SetupActivitiesDelegate: AnyObject {
    /// The open projects' stores, the hidden members of folders of several and the places on servers.
    var storesAndPlaces: [ProjectStore] { get }
}

/// The corner's activities of the setups under way in the open projects, and the machine an activity of a project is
/// on.
package final class SetupActivities {
    /// The activity of each setup under way, by its store, workspace and kind (``follow()``).
    private var handles: [String: ActivityHandle] = [:]
    package let activities: ActivityCenter
    private let machines: MachineStore
    /// The app, which lists the stores.
    weak var delegate: (any SetupActivitiesDelegate)?

    init(activities: ActivityCenter, machines: MachineStore) {
        self.activities = activities
        self.machines = machines
    }

    /// The machine of the copy of `store`, as the corner's list groups an activity of it.
    package func activityMachine(of store: ProjectStore) -> ActivityMachine {
        activityMachine(of: store.model)
    }

    private func activityMachine(of model: ProjectModel) -> ActivityMachine {
        guard let host = model.services.server?.id else { return .thisMac }
        return .server(machines.serverName(of: host) ?? model.project.name)
    }

    /// Keeps a background activity for each setup and full setup under way in the open projects, this Mac's and those
    /// a server runs itself; again whenever they change, so one ends however its setup did, a project closed among
    /// the ways.
    func follow() {
        let running = withObservationTracking {
            runningSetupActivities()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        for (key, handle) in handles where running[key] == nil {
            handle.end()
            handles[key] = nil
        }
        for (key, setup) in running {
            if let handle = handles[key] {
                handle.update { $0.detail = setup.command }
                continue
            }
            handles[key] = begin(setup)
        }
    }

    /// A setup under way, as its activity names it.
    struct RunningSetupActivity {
        weak var store: (any SetupActivityProject)?
        var workspace: String
        /// Where it runs: a listed workspace's folder, or a workspace still being made.
        var place: Place
        var isFull: Bool
        /// The first line of its command.
        var command: String
        /// True when a server runs it itself: it goes on there after a quit.
        var onServer: Bool

        enum Place {
            case workspace(URL)
            case creating(PendingWorkspace.ID)
        }
    }

    /// Every setup and full setup under way in the open projects, by store and workspace.
    private func runningSetupActivities() -> [String: RunningSetupActivity] {
        var seen = Set<ObjectIdentifier>()
        var running: [String: RunningSetupActivity] = [:]
        for store in delegate?.storesAndPlaces ?? [] where seen.insert(ObjectIdentifier(store)).inserted {
            for workspace in store.workspaces {
                let key = PathKey.normalized(workspace.path)
                let setup = { (isFull: Bool, command: String, onServer: Bool) in
                    running["\(ObjectIdentifier(store)):\(key):\(isFull)"] = RunningSetupActivity(
                        store: store,
                        workspace: workspace.name,
                        place: .workspace(workspace.path),
                        isFull: isFull,
                        command: command,
                        onServer: onServer
                    )
                }
                if let command = store.setups.running[key] { setup(false, command, false) }
                if let command = store.setups.runningFull[key] { setup(true, command, false) }
                if let server = store.setups.serverSetup(at: workspace.path) {
                    setup(server.isFull, server.command, true)
                }
            }
            for pending in store.creations.pending where !pending.name.isEmpty {
                guard let command = pending.setupCommand else { continue }
                running["\(ObjectIdentifier(store)):creating:\(pending.id)"] = RunningSetupActivity(
                    store: store,
                    workspace: pending.name,
                    place: .creating(pending.id),
                    isFull: false,
                    command: command,
                    onServer: false
                )
            }
        }
        return running
    }

    private func begin(_ setup: RunningSetupActivity) -> ActivityHandle {
        let store = setup.store
        let name = setup.isFull ? "Full setup" : "Setup"
        let place = setup.place
        return activities.begin(
            setup.isFull ? "Running full setup of \(setup.workspace)" : "Setting up \(setup.workspace)",
            on: (store?.model).map(activityMachine(of:)) ?? .thisMac,
            place: store?.model.project.name,
            detail: setup.command,
            by: .user,
            afterQuit: setup.onServer ? .resumesOnLaunch : .startsOver,
            cancel: ActivityCancel(title: "\(name) of \(setup.workspace) stopped") { [weak store] in
                switch place {
                case .workspace(let path): Task { await store?.setups.stopSetup(at: path) }
                case .creating(let id): store?.creations.stopSetup(of: id)
                }
            }
        )
    }
}

extension SetupActivities: ProjectActivitiesApp {}

@MainActor
protocol SetupActivityProject: AnyObject {
    var model: ProjectModel { get }
    var setups: WorkspaceSetups { get }
    var creations: WorkspaceCreation { get }
}

extension ProjectStore: SetupActivityProject {}
