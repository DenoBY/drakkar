import DrakkarModel
import Foundation
import Observation

extension AppStore {
    /// The machine of the copy of `store`, as the corner's list groups an activity of it.
    package func activityMachine(of store: ProjectStore) -> ActivityMachine {
        guard let host = store.services.server?.id else { return .thisMac }
        return .server(machines.serverName(of: host) ?? store.project.name)
    }

    /// Keeps a background activity for each setup and full setup under way in the open projects, this Mac's and those
    /// a server runs itself; again whenever they change, so one ends however its setup did, a project closed among
    /// the ways.
    func followSetupActivities() {
        let running = withObservationTracking {
            runningSetupActivities()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSetupActivities() }
        }
        for (key, handle) in setupActivities where running[key] == nil {
            handle.end()
            setupActivities[key] = nil
        }
        for (key, setup) in running {
            if let handle = setupActivities[key] {
                handle.update { $0.detail = setup.command }
                continue
            }
            setupActivities[key] = begin(setup)
        }
    }

    /// A setup under way, as its activity names it.
    struct RunningSetupActivity {
        weak var store: ProjectStore?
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
        for store in allStores + placeStores where seen.insert(ObjectIdentifier(store)).inserted {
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
            on: store.map(activityMachine(of:)) ?? .thisMac,
            place: store?.project.name,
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
