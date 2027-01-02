import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

@MainActor
protocol OpenTabsApp: AnyObject {
    var appWindows: AppWindows { get }
    var placeStores: [ProjectStore] { get }
    var scratch: ScratchStore { get }
    var knownProjects: KnownProjects { get }
    var machines: MachineStore { get }
    var serverAgents: ServerAgents { get }
    var devices: DevicesStore { get }
}

extension AppStore: OpenTabsApp {}

@MainActor
final class OpenTabsTelling {
    private weak var app: (any OpenTabsApp)?
    private var tellers: [HostID: HostTabsTeller] = [:]

    /// The least time between two looks at the tabs: a turn changes the word of its row several times a second.
    private static let pause = Duration.milliseconds(300)

    init(app: any OpenTabsApp) {
        self.app = app
    }

    func start() -> Task<Void, Never> {
        let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        changed.yield()
        return Task {
            for await _ in changes {
                withObservationTracking {
                    tell()
                } onChange: {
                    changed.yield()
                }
                try? await Task.sleep(for: Self.pause)
            }
        }
    }

    private func tell() {
        guard let app else { return }
        let mac = app.machines.thisMac
        teller(of: mac.id, client: mac.client).wants(app.devices.isKnownToHaveNone ? nil : tabsOfThisMac(of: app))
        let places = Dictionary(grouping: app.placeStores) { $0.services.server?.id }
        let hosts = Set(places.keys.compactMap(\.self)).union(app.scratch.tabs.compactMap(\.machine))
        for host in hosts {
            guard let client = app.machines.currentClient(of: host) else { continue }
            let stores = places[host] ?? []
            guard !stores.contains(where: { $0.tabState.layoutToRestore != nil }) else { continue }
            teller(of: host, client: client).wants(tabs(in: stores, scratchOn: host, of: app))
        }
        for (host, teller) in tellers where host != mac.id && !hosts.contains(host) { teller.wants(nil) }
    }

    private func tabsOfThisMac(of app: any OpenTabsApp) -> OpenTabs {
        tabs(in: app.appWindows.projects.filter { !$0.isServerPlace }, scratchOn: nil, of: app)
    }

    private func teller(of host: HostID, client: HostClient) -> HostTabsTeller {
        if let teller = tellers[host], teller.client === client { return teller }
        let teller = HostTabsTeller(client: client)
        tellers[host] = teller
        return teller
    }

    private func tabs(in stores: [ProjectStore], scratchOn host: HostID?, of app: any OpenTabsApp) -> OpenTabs {
        let told = host.map { app.serverAgents.setupsServersTell[$0] ?? [:] }
        let places = stores.flatMap { store in
            store.openPlaces(
                ofProject: app.knownProjects.projectId(ofProjectAt: store.tabStore.project.root),
                toldByServer: told
            )
        }
        return OpenTabs(places: places + [app.scratch.openPlace(on: host)].compactMap(\.self))
    }
}

/// Tells one host the tabs when they changed since, and again on each new connection to it: the host forgets them with
/// the last.
@MainActor
private final class HostTabsTeller {
    let client: HostClient
    private var wanted: OpenTabs?
    private var told: OpenTabs?
    private var isToldKnown = true
    private let wake: AsyncStream<Void>.Continuation
    private var work: [Task<Void, Never>] = []
    private var retry: Task<Void, Never>?
    private var retryPause = firstRetryPause

    private static let firstRetryPause = Duration.seconds(1)
    private static let longestRetryPause = Duration.seconds(300)
    private static let log = DrakkarLog(.system)

    init(client: HostClient) {
        self.client = client
        let (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.wake = wake
        work = [
            Task { [weak self] in
                for await _ in await client.connections() {
                    self?.told = nil
                    self?.isToldKnown = true
                    self?.retryPause = Self.firstRetryPause
                    wake.yield()
                }
            },
            Task { [weak self] in
                for await _ in wakes { await self?.tell() }
            },
        ]
    }

    isolated deinit {
        for task in work { task.cancel() }
        retry?.cancel()
        wake.finish()
    }

    func wants(_ tabs: OpenTabs?) {
        guard wanted != tabs else { return }
        wanted = tabs
        wake.yield()
    }

    private func tell() async {
        retry?.cancel()
        retry = nil
        let tabs = wanted
        guard tabs != told || !isToldKnown else { return }
        do throws(HostError) {
            try await HostProjects(client: client).tell(tabs)
            told = tabs
            isToldKnown = true
            retryPause = Self.firstRetryPause
        } catch {
            isToldKnown = false
            Self.log.info("A host did not take the open tabs", error: error)
            await tellAgainLater()
        }
    }

    private func tellAgainLater() async {
        guard case .connected(_, .compatible) = await client.state else { return }
        let pause = retryPause
        retryPause = min(pause * 2, Self.longestRetryPause)
        retry = Task { [wake] in
            guard (try? await Task.sleep(for: pause)) != nil else { return }
            wake.yield()
        }
    }
}

extension ProjectStore {
    /// A server's host runs the setups of the workspaces it makes and tells them; on this Mac, `nil`, the window does.
    fileprivate func openPlaces(ofProject id: ProjectID, toldByServer told: [UUID: WorkspaceSetup]?) -> [OpenPlace] {
        let listed = workspaceTree.map(\.workspace).flatMap { [$0] + agentWorktrees(of: $0) }
        let open = { [self] (copy: WorkspaceModel) -> OpenPlace? in
            let tabs = tabs(for: copy).compactMap(openTab)
            guard let agentID = tabs.first?.agents.first?.agentID else {
                return placeOfAwaitedAgent(in: copy, ofProject: id, toldByServer: told)
            }
            let note = copy.isMain ? mainRowNote : copy.isWorkspace ? noteWithoutCommands(for: copy) : ""
            return OpenPlace(
                address: address(of: copy, ofProject: id) ?? .agent(agentID),
                project: id,
                name: copy.isMain ? mainRowName : copy.name,
                note: note.isEmpty ? nil : note,
                tabs: tabs
            )
        }
        return ([main] + agentWorktrees(of: main) + listed).compactMap(open)
            + (told == nil ? placesBeingCreated(ofProject: id) : []) + model.externalWorktrees.compactMap(open)
    }

    private func placeOfAwaitedAgent(
        in copy: WorkspaceModel,
        ofProject id: ProjectID,
        toldByServer told: [UUID: WorkspaceSetup]?
    ) -> OpenPlace? {
        guard case .workspace(_, let workspace)? = address(of: copy, ofProject: id) else { return nil }
        let setup =
            if let told { told[workspace] } else { isBeingCreated(copy) ? nil : setups.told(of: copy) }
        guard let setup, setup.agent != nil else { return nil }
        return OpenPlace(workspace: workspace, project: id, name: copy.name, setup: setup)
    }

    private func placesBeingCreated(ofProject id: ProjectID) -> [OpenPlace] {
        creations.pending.compactMap { pending in
            guard pending.agent.isAgent, let workspace = pending.workspaceID else { return nil }
            return OpenPlace(workspace: workspace, project: id, name: pending.rowName, setup: pending.setup)
        }
    }

    private func address(of copy: WorkspaceModel, ofProject id: ProjectID) -> WorkspaceAddress? {
        if copy.isMain { return .main(project: id) }
        guard copy.isWorkspace else { return nil }
        return groups.markedID(of: copy).map { .workspace(project: id, id: $0) }
    }

    private func openTab(_ tab: TabModel) -> OpenTab? {
        let agents = tab.orderedPanes.filter(\.kind.isAgent).map { pane in
            pane.openAgent(titled: tabState.title(of: pane))
        }
        guard !agents.isEmpty else { return nil }
        return OpenTab(id: tab.id, title: AgentTurn.listedTitle(tabState.title(of: tab)), agents: agents)
    }
}

extension OpenPlace {
    fileprivate init(workspace: UUID, project: ProjectID, name: String, setup: WorkspaceSetup) {
        self.init(
            address: .workspace(project: project, id: workspace),
            project: project,
            name: name,
            note: setup.rowNote,
            tabs: []
        )
    }
}

extension WorkspaceSetup {
    fileprivate var rowNote: String? {
        switch state {
        case .preparing, .waitsForApproval: "creating…"
        case .running: "setting up"
        case .failed: WorkspaceSetupStatus.failedNote(projects: projects ?? [])
        case .stopped: WorkspaceSetupStatus.stoppedNote
        default: agent == .held ? "agent did not start" : nil
        }
    }
}

extension ScratchStore {
    fileprivate func openPlace(on host: HostID?) -> OpenPlace? {
        let open = tabs.filter { $0.machine == host && $0.agent.isAgent }.map { tab in
            let title = title(of: tab)
            let agent =
                tab.pane?.openAgent(titled: title)
                ?? OpenTabAgent(
                    agentID: nil,
                    agent: tab.agent,
                    session: tab.session,
                    title: AgentTurn.listedTitle(title),
                    isRunning: false
                )
            return OpenTab(id: tab.id, title: AgentTurn.listedTitle(title), agents: [agent])
        }
        return open.isEmpty ? nil : OpenPlace(address: nil, name: Self.name, note: nil, tabs: open)
    }
}

extension PaneModel {
    fileprivate func openAgent(titled title: String) -> OpenTabAgent {
        OpenTabAgent(
            agentID: agentID,
            agent: kind,
            session: persistedState.sessionID,
            title: AgentTurn.listedTitle(title),
            isRunning: isUp,
            status: displayStatus
        )
    }
}

extension AgentTurn {
    fileprivate static func listedTitle(_ title: String) -> String { listedLine(of: title) ?? title }
}
