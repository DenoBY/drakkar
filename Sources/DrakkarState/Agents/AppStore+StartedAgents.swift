import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation
import os

private nonisolated let startedAgentsLog = Logger(subsystem: "dev.drakkar", category: "agents")

/// The state of a server's `agentStarts` topic.
struct AgentStartsSnapshot: Codable, Hashable {
    var started: [HostStartedAgent] = []
    var waiting: [HostSetupWait] = []
    /// `nil` from a host that tells none.
    var running: [HostRunningSetup]?
}

/// What the window keeps of a server whose own agents' starts it follows.
struct FollowedStartsHost {
    let client: HostClient
    /// The agents the server started that the window has not shown yet, by pane.
    var unshown: [String: HostStartedAgent] = [:]
    /// The setups that wait for the user there, by workspace.
    var waits: [String: HostSetupWait] = [:]
    /// The saves of its agents' workspace settings the window took, which it makes once.
    var saves: Set<UUID> = []
    let following: Task<Void, Never>
}

// A server's agent's `create_workspaces` runs on the server with no Mac: its host starts each child's agent itself
// (`HostEngine+WorkspaceCreate`). The window shows each such agent as a background tab of its workspace in the place, as
// it shows its own agents' children, with the same "claude created N workspaces" notice; a child's setup the user has
// not approved asks "Run this setup?" on the place's tab, and the server starts the agent once the answer reaches it
// with the Mac's settings (``AppStore/followAgentSettings(of:client:)``).
extension AppStore {
    /// Follows the agents the server `host` starts itself and the setups that wait before it does, through `client`,
    /// once per client; a place opened since shows those it holds.
    func followServerStarts(of host: HostID, client: HostClient) {
        if let followed = startsFollowing[host], followed.client === client {
            for wait in followed.waits.values { ask(wait, on: host) }
            showStartedAgents(of: host)
            return
        }
        startsFollowing[host]?.following.cancel()
        let following = Task { [weak self] in
            for await delivery in client.follow([.agentStarts], afterLag: .fromSnapshots, retryDelay: .seconds(1)) {
                self?.takeStarts(delivery, from: host)
            }
        }
        startsFollowing[host] = FollowedStartsHost(client: client, following: following)
    }

    /// Takes what the server `host` told of the agents it started and the setups that wait there.
    func takeStarts(_ delivery: EventDelivery, from host: HostID) {
        switch delivery {
        case .snapshot(_, let snapshots):
            guard let payload = snapshots.first(where: { $0.topic == .agentStarts })?.payload,
                let snapshot = try? payload.decode(AgentStartsSnapshot.self)
            else { return }
            take(snapshot, from: host)
        case .event(let event):
            take(event, from: host)
        }
    }

    /// Takes the server's agents and waiting setups in place of what the window knew of them.
    private func take(_ snapshot: AgentStartsSnapshot, from host: HostID) {
        startsFollowing[host]?.unshown = Dictionary(snapshot.started.map { ($0.agentID, $0) }) { _, last in last }
        let waits = Dictionary(snapshot.waiting.map { ($0.workspace, $0) }) { _, last in last }
        for (gone, wait) in startsFollowing[host]?.waits ?? [:] where waits[gone] == nil {
            settle(gone, wait: wait, on: host)
        }
        startsFollowing[host]?.waits = waits
        let running = Dictionary((snapshot.running ?? []).map { ($0.workspace, $0) }) { _, last in last }
        if serverRunningSetups[host] != running { serverRunningSetups[host] = running }
        for wait in waits.values { ask(wait, on: host) }
        showStartedAgents(of: host)
    }

    /// Takes one event of the server's `agentStarts`.
    private func take(_ event: HostEvent, from host: HostID) {
        switch event.kind {
        case AgentStartsEventKind.started:
            guard let started = try? event.payload.decode(HostStartedAgent.self) else { return }
            startsFollowing[host]?.unshown[started.agentID] = started
            showStartedAgents(of: host)
        case AgentStartsEventKind.forgotten:
            startsFollowing[host]?.unshown[event.key] = nil
        case AgentStartsEventKind.waiting, AgentStartsEventKind.settled, AgentStartsEventKind.setupRunning,
            AgentStartsEventKind.setupEnded:
            takeSetup(event, from: host)
        case AgentStartsEventKind.settingsSave:
            guard let save = try? event.payload.decode(AgentSettingsSave.self) else { return }
            saveSettings(save, of: host)
        default:
            break
        }
    }

    /// Takes one event of the server's `agentStarts` about a setup that waits for the user or that it runs itself.
    private func takeSetup(_ event: HostEvent, from host: HostID) {
        switch event.kind {
        case AgentStartsEventKind.waiting:
            guard let wait = try? event.payload.decode(HostSetupWait.self) else { return }
            startsFollowing[host]?.waits[wait.workspace] = wait
            ask(wait, on: host)
        case AgentStartsEventKind.settled:
            let wait = startsFollowing[host]?.waits.removeValue(forKey: event.key)
            settle(event.key, wait: wait, on: host)
        case AgentStartsEventKind.setupRunning:
            guard let running = try? event.payload.decode(HostRunningSetup.self) else { return }
            serverRunningSetups[host, default: [:]][running.workspace] = running
        case AgentStartsEventKind.setupEnded:
            serverRunningSetups[host]?[event.key] = nil
        default:
            break
        }
    }

    /// Saves the workspace settings an agent of the server `host` asked to save, and tells the server the answer.
    ///
    /// The user keeps the settings of the server's projects on this Mac: the window saves them as it saves its own
    /// agents'. A pane the window does not show in a place of that server gets no answer from here.
    private func saveSettings(_ save: AgentSettingsSave, of host: HostID) {
        // Another client asked makes it: two Macs that show the agent must not both save.
        guard let client = startsFollowing[host]?.client, save.client == client.connectionID.uuidString,
            startsFollowing[host]?.saves.insert(save.id).inserted == true
        else { return }
        Task { [weak self] in
            var answer: AgentToolAnswer?
            if let self, self.place(ofAgent: save.agentID)?.project.services.server?.id == host {
                let broker = WorkspaceSettingsToolBroker(app: self, workspaces: AgentWorkspaceBroker(app: self))
                let result = await broker.call(
                    tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                    arguments: save.arguments,
                    agentID: save.agentID
                )
                answer = AgentToolAnswer(text: result.text, isError: result.isError)
            }
            // A server gone meanwhile asks no more: its agent learns that nothing was saved.
            _ = try? await client.call(.agentSettingsSaved, AgentSettingsSaved(id: save.id, answer: answer))
        }
    }

    /// The setup or full setup the server `host` runs itself in the workspace at `folder`, for its agents' tools or the
    /// workspaces they create; `nil` when it runs none there.
    func serverSetup(at folder: URL, on host: HostID) -> HostRunningSetup? {
        serverRunningSetups[host]?[PathKey.normalized(folder)]
    }

    /// Stop setup of a setup the server `host` runs itself in the workspace at `folder`.
    func stopServerSetup(at folder: URL, on host: HostID) async {
        guard
            let client = startsFollowing[host]?.client
                ?? placeStores.first(where: {
                    $0.services.server?.id == host
                })?.services.server?.client
        else { return }
        do {
            _ = try await client.call(.agentSetupStop, AgentSetupStopParams(workspace: PathKey.normalized(folder)))
        } catch {
            startedAgentsLog.error("The server did not stop its setup: \(String(describing: error))")
        }
    }

    /// The open place of the server `host` that is a folder of several repositories holding the project at `root`,
    /// `nil` when the window shows none.
    private func folderPlace(of host: HostID, holding root: URL) -> ProjectStore? {
        let key = PathKey.normalized(root)
        return placeStores.first { store in
            store.services.server?.id == host
                && store.repository.projects.contains { !$0.isRoot && PathKey.normalized($0.path) == key }
        }
    }

    /// The open place of the server `host` at `root`, `nil` when the window shows none.
    private func place(of host: HostID, at root: String) -> ProjectStore? {
        let key = PathKey.normalized(URL(filePath: root, directoryHint: .isDirectory))
        return placeStores.first { $0.services.server?.id == host && PathKey.normalized($0.project.root) == key }
    }

    // MARK: - Agents

    /// Shows each agent the server `host` started that a place lists the workspace of; the others wait for their place
    /// to open or list it.
    private func showStartedAgents(of host: HostID) {
        guard let unshown = startsFollowing[host]?.unshown, !unshown.isEmpty else { return }
        // By the agent that created them: the workspaces of its call come together.
        var shown: [String: CreatedBatch] = [:]
        var waiting: [ProjectStore] = []
        for started in unshown.values.sorted(by: { $0.agentID < $1.agentID }) {
            guard let store = place(of: host, at: started.workspace.project), store.isPlaceLive else { continue }
            switch show(started, in: store) {
            case .shown(let name):
                startsFollowing[host]?.unshown[started.agentID] = nil
                shown[started.requester ?? "", default: CreatedBatch(store: store, requester: started.requester)]
                    .names.append(name)
            case .alreadyShown:
                startsFollowing[host]?.unshown[started.agentID] = nil
            case .notListed:
                if !waiting.contains(where: { $0 === store }) { waiting.append(store) }
            }
        }
        for batch in shown.values {
            let asker = batch.requester.flatMap(UUID.init(uuidString:)).flatMap { id in
                batch.store.tabs.first { $0.panes[id] != nil }
            }
            let parent = asker.map(batch.store.workspace(of:)) ?? batch.store.main
            notifyCreated(batch.names, parent: parent, in: batch.store, asker: asker)
        }
        for store in waiting { showWhenListed(host, in: store) }
    }

    /// The workspaces one agent created that the window shows together.
    private struct CreatedBatch {
        let store: ProjectStore
        var names: [String] = []
        /// The pane of the agent that created them.
        let requester: String?

        init(store: ProjectStore, requester: String?) {
            self.store = store
            self.requester = requester
        }
    }

    /// How showing one started agent went.
    private enum ShowStart {
        /// Shown in a tab named after its workspace.
        case shown(String)
        /// A pane of the window shows it already, as one restored with the place's tabs.
        case alreadyShown
        /// The place does not list its workspace yet.
        case notListed
    }

    /// Shows `started` as a background tab of its workspace in `store`, attached to the session the server runs it in.
    private func show(_ started: HostStartedAgent, in store: ProjectStore) -> ShowStart {
        guard let id = UUID(uuidString: started.agentID) else { return .alreadyShown }
        let shown = (allStores + placeStores).contains { store in store.tabs.contains { $0.panes[id] != nil } }
        if shown { return .alreadyShown }
        let key = PathKey.normalized(URL(filePath: started.workspace.folder, directoryHint: .isDirectory))
        guard let workspace = store.workspaces.first(where: { PathKey.normalized($0.path) == key }) else {
            return .notListed
        }
        let tab = TabModel(workspacePath: workspace.path)
        let pane = PaneModel(id: id, kind: started.agent, directory: workspace.path)
        tab.add(pane, beside: nil, axis: .sideBySide)
        let name = store.toolName(of: workspace)
        tab.rename(name)
        // In the strip, running, but the user stays where he is.
        tab.setOpen(false)
        store.tabs.append(tab)
        workspace.lastAgent = started.agent
        workspace.markStopped(nil)
        reattachServerAgent(in: pane, to: started.session, or: .resume(sessionID: started.sessionID), of: store)
        scheduleSave()
        return .shown(name)
    }

    /// Shows the agents the server `host` started once `store` lists their workspaces.
    private func showWhenListed(_ host: HostID, in store: ProjectStore) {
        withObservationTracking {
            _ = store.workspaces.count
        } onChange: { [weak self] in
            Task { @MainActor in self?.showStartedAgents(of: host) }
        }
    }

    // MARK: - Setups

    /// Asks "Run this setup?" on the place of the workspace whose setup waits on the server `host`; the server runs it
    /// and starts the agent once the answer reaches it.
    private func ask(_ wait: HostSetupWait, on host: HostID) {
        if let group = wait.group {
            // A project of a workspace of several repositories: the folder's place asks for all its waiting projects.
            let root = URL(filePath: wait.project, directoryHint: .isDirectory)
            folderPlace(of: host, holding: root)?.askHostGroupSetup(
                at: URL(filePath: group, directoryHint: .isDirectory),
                project: root,
                commands: wait.commands,
                origin: wait.origin
            )
            return
        }
        guard let store = place(of: host, at: wait.project) else { return }
        let folder = URL(filePath: wait.workspace, directoryHint: .isDirectory)
        guard !store.waitsForApproval(folder) else { return }
        store.askApproval(
            wait.commands.setup ?? "",
            commands: wait.commands,
            origin: wait.origin,
            for: SetupWaiter(workspace: folder, agent: .defaultAgent, startsOnHost: true)
        )
    }

    /// Takes the workspace at `folder` out of "Run this setup?" on the places of the server `host`: its setup, `wait`
    /// when the window knew it, no longer waits there.
    private func settle(_ folder: String, wait: HostSetupWait?, on host: HostID) {
        if let wait, let group = wait.group {
            let root = URL(filePath: wait.project, directoryHint: .isDirectory)
            folderPlace(of: host, holding: root)?.settleHostGroupSetup(
                at: URL(filePath: group, directoryHint: .isDirectory),
                project: root
            )
            return
        }
        let key = PathKey.normalized(URL(filePath: folder, directoryHint: .isDirectory))
        for store in placeStores where store.services.server?.id == host {
            let approvals = store.setupApprovals.compactMap { $0.without(key) }
            if approvals != store.setupApprovals { store.setupApprovals = approvals }
        }
    }
}
