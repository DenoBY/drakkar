import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

@MainActor
protocol SetupsApp: AnyObject {
    var appWindows: AppWindows { get }
    var knownProjects: KnownProjects { get }
}

extension AppStore: SetupsApp {}

@MainActor
final class SetupsTelling {
    private weak var app: (any SetupsApp)?
    private let client: HostClient
    private var told: [ToldSetup]?

    /// The least time between two looks: the copy into a new workspace tells its progress many times a second.
    private static let pause = Duration.milliseconds(100)
    private static let retryPause = Duration.seconds(1)
    private static let log = DrakkarLog(.workspaces)

    init(client: HostClient, app: any SetupsApp) {
        self.client = client
        self.app = app
    }

    func start() -> [Task<Void, Never>] {
        let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return [
            // The host forgets them with the connection that told them.
            Task {
                for await _ in await client.connections() {
                    told = nil
                    changed.yield()
                }
            },
            Task {
                for await _ in changes {
                    let shown = withObservationTracking {
                        setups()
                    } onChange: {
                        changed.yield()
                    }
                    let isTaken = await tell(shown)
                    if !isTaken { changed.yield() }
                    try? await Task.sleep(for: isTaken ? Self.pause : Self.retryPause)
                }
            },
        ]
    }

    private func setups() -> [ToldSetup] {
        guard let app else { return [] }
        return app.appWindows.projects.filter { !$0.isServerPlace }.flatMap { project in
            project.toldSetups(ofProject: app.knownProjects.projectId(ofProjectAt: project.project.root))
        }
    }

    private func tell(_ setups: [ToldSetup]) async -> Bool {
        guard setups != told else { return true }
        do throws(HostError) {
            try await HostProjects(client: client).tell(setups)
            told = setups
            return true
        } catch {
            Self.log.error("This Mac's host did not take the setups", error: error)
            return false
        }
    }
}

extension ProjectStore {
    func toldSetups(ofProject id: ProjectID) -> [ToldSetup] {
        let made = creations.pending.compactMap { pending in
            pending.addedFolder.map {
                ToldSetup(project: id, folder: $0, id: pending.workspaceID, setup: pending.setup)
            }
        }
        let listed = model.workspaces.compactMap { workspace -> ToldSetup? in
            guard !isBeingCreated(workspace), let setup = setups.told(of: workspace) else { return nil }
            let marked = groups.workspaceGroup(of: workspace)?.id ?? workspace.record.id
            return ToldSetup(project: id, folder: workspace.path, id: marked, setup: setup)
        }
        return made + listed
    }

    func act(_ action: WorkspaceSetup.Action, onSetupAt folder: URL, by device: String? = nil) -> Bool {
        let key = PathKey.normalized(folder)
        if let pending = creations.pending.first(where: { $0.addedFolder.map(PathKey.normalized) == key }) {
            guard pending.setup.actions.contains(action) else { return false }
            creations.stopSetup(of: pending.id)
            return true
        }
        guard let workspace = workspace(spelledAnyWay: folder),
            setups.told(of: workspace)?.actions.contains(action) == true
        else { return false }
        switch action {
        case .stop: Task { await setups.stopSetup(at: workspace.path) }
        case .runAgain: Task { await setups.runFailedSetupAgain(in: workspace.path, by: device, inFront: false) }
        case .startAgent: setups.startAgentDespiteSetup(in: workspace.path, by: device, inFront: false)
        default: return false
        }
        return true
    }
}

extension PendingWorkspace {
    var setup: WorkspaceSetup {
        let agent: WorkspaceSetup.AwaitedAgent? = agent.isAgent ? .comes : nil
        return setupCommand == nil
            ? WorkspaceSetup(.preparing, agent: agent) : WorkspaceSetup(.running, agent: agent, actions: [.stop])
    }
}
