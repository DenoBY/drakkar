import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

private nonisolated let serverAgentLog = DrakkarLog(.agents)

/// What the agents of the servers' places need from the app: the stores of the places, the saves of an agent's
/// workspace settings, the notices of created workspaces and a save once the panes changed.
@MainActor
protocol ServerAgentsDelegate: AnyObject {
    var placeStores: [ProjectStore] { get }
    func owner(of pane: PaneModel) -> (ProjectStore, TabModel)?
    /// The notices of created workspaces.
    var noticesApp: any ProjectNoticesApp { get }
    /// Saves the workspace settings an agent of the server `host` asked to save; `nil` when the window shows no such
    /// agent there.
    func saveWorkspaceSettings(_ save: AgentSettingsSave, of host: HostID) async -> AgentToolAnswer?
    func scheduleSave()
}

/// What the agents of the servers' places need from this Mac's agents: the agents that run, and what starts and follows
/// them.
@MainActor
protocol ServerAgentRunsDelegate: AnyObject {
    func runningAgent(_ agentID: String) -> RunningAgent?
    func cannotLaunchAgent(in pane: PaneModel, start: AgentStart)
    func agentStarts(in pane: PaneModel)
    func followAgents(of host: HostID, client: HostClient) -> Task<Void, Never>
}

extension AgentRuns: ServerAgentRunsDelegate {}

struct AgentOnServer {
    let session: TerminalSessionID
    let client: HostClient
    let terminals: any ServerTerminals
    let start: AgentStart
}

/// The agents of servers' places, those of Scratch's tabs and the Inbox's sessions on servers.
///
/// The server's host launches each with its own Claude Code and files (`agent.run`) in a session there, the pane's
/// surface attaches to it, and the server's `agents` topic drives the pane's status. The window also tells the servers'
/// hosts the settings their agents go by, and takes the agents and setups they start themselves.
@Observable
package final class ServerAgents {
    /// Tells each server's host where the agents of its places' panes work, by host.
    @ObservationIgnored var serverPlacements: [HostID: (client: HostClient, placements: AgentPlacements)] = [:]
    /// Follows what each server's host tells of its agents, by host, with the client it follows through.
    @ObservationIgnored private var serverAgentFollowing: [HostID: (client: HostClient, task: Task<Void, Never>)] = [:]
    /// Tells each server's host the Mac's settings its agents go by, by host.
    @ObservationIgnored var settingsFollowing: [HostID: FollowedSettingsHost] = [:]
    /// True once a change of the settings servers' agents go by is told to every followed server.
    @ObservationIgnored var observesAgentSettings = false
    /// Follows the agents each server's host starts itself and the setups that wait before it does, by host.
    @ObservationIgnored var startsFollowing: [HostID: FollowedStartsHost] = [:]
    /// The setups each server's host runs itself, by host and the normalized path of their workspace: their rows read
    /// as setting up, with Stop setup.
    package internal(set) var serverRunningSetups: [HostID: [String: HostRunningSetup]] = [:]
    var setupsServersTell: [HostID: [UUID: WorkspaceSetup]] = [:]
    let services: StoreServices
    let machines: MachineStore
    let appSettings: AppSettings
    let preferences: Preferences
    let scratch: ScratchStore
    let inboxPanes: InboxPanes
    /// Tells this Mac's host where the agent of each pane works.
    let agentPlacements: AgentPlacements
    /// The hosts' logs and shells, whose sessions end at the quit.
    let serverPlaces: ServerPlaces
    /// The open projects, whose stores show the agents the servers start.
    let appWindows: AppWindows
    /// The app, which knows the stores of the places and the agents that run.
    @ObservationIgnored weak var delegate: (any ServerAgentsDelegate)?
    /// This Mac's agents, which know the agents that run and start and follow them.
    @ObservationIgnored weak var runs: (any ServerAgentRunsDelegate)?

    init(
        services: StoreServices,
        machines: MachineStore,
        appSettings: AppSettings,
        preferences: Preferences,
        scratch: ScratchStore,
        inboxPanes: InboxPanes,
        agentPlacements: AgentPlacements,
        serverPlaces: ServerPlaces,
        appWindows: AppWindows
    ) {
        self.services = services
        self.machines = machines
        self.appSettings = appSettings
        self.preferences = preferences
        self.scratch = scratch
        self.inboxPanes = inboxPanes
        self.agentPlacements = agentPlacements
        self.serverPlaces = serverPlaces
        self.appWindows = appWindows
    }

    var placeStores: [ProjectStore] { delegate?.placeStores ?? [] }
}

extension ServerAgents {
    /// Starts the agent of `pane` in the server's place `store`: a new session when `start` is `nil`.
    func launchServerAgent(in pane: PaneModel, start: AgentStart?, of store: ProjectStore) {
        let start = (start ?? .new()).givingID(pane.kind.newSessionID())
        pane.begin(start)
        runs?.agentStarts(in: pane)
        endServerSessions(of: [pane])
        pane.command = nil
        pane.launch.serverFailure = nil
        pane.launch.failure = nil
        // A start begun meanwhile, such as a Restart, takes the pane: this one's answer is dropped then.
        let attempt = UUID()
        pane.launch.attempt = attempt
        Task { [weak self] in
            await self?.startServerAgent(in: pane, start: start, of: store, attempt: attempt)
        }
    }

    private func startServerAgent(in pane: PaneModel, start: AgentStart, of store: ProjectStore, attempt: UUID) async {
        guard let (host, client) = store.services.server, let terminals = store.services.serverTerminals,
            let tab = store.tab(of: pane)
        else {
            runs?.cannotLaunchAgent(in: pane, start: start)
            return
        }
        let size = TerminalSize(grid: pane.terminalGrid)
        let placement = AgentPlacement(agentID: pane.agentID, workspace: store.agentWorkspace(of: tab))
        let params = AgentRunParams(
            agent: pane.kind,
            session: start,
            cwd: pane.directory.path(percentEncoded: false),
            environment: store.worktrees.workspaceEnvironment(of: tab),
            size: size,
            placement: placement,
            asksTrust: store.workspace(of: tab).record.createdBy == .user
        )
        serverPlacements(of: host, client: client).started(placement)
        pane.launch.unlaunched = nil
        pane.launch.unready = nil
        let session: TerminalSessionID
        do {
            guard case .session(let opened) = try await client.call(.agentRun, params) else {
                throw HostError.internal
            }
            session = opened
        } catch {
            serverAgentLog.error("The server did not start the agent", error: error)
            if runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt {
                runs?.cannotLaunchAgent(in: pane, start: start)
                // Its strip says why, as the server told it, with Retry and the way to fix it.
                let failure = (error as? HostError).map(ServerStartFailure.init) ?? .refused(ErrorText.of(error))
                store.panePrograms.paneDidNotStart(pane, onServer: failure)
            }
            return
        }
        // Re-check after await: the pane may have been closed, or its agent started again, meanwhile.
        guard runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt else {
            PanePrograms.close(session, on: client)
            return
        }
        guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
            PanePrograms.close(session, on: client)
            if runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt {
                runs?.cannotLaunchAgent(in: pane, start: start)
            }
            return
        }
        guard runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt else {
            await terminals.release(pane: pane.id)
            PanePrograms.close(session, on: client)
            return
        }
        pane.serverSession = ServerSession(id: session, client: client)
        pane.command = command
        pane.generation += 1
        delegate?.scheduleSave()
    }

    /// Starts again the agents of the places on the server `host` whose start failed for want of the agent's program,
    /// once its setup installed it.
    package func startAgentsThatLackedTheirProgram(on host: HostID) {
        for store in placeStores where store.services.server?.id == host {
            for pane in store.tabs.flatMap(\.orderedPanes) where pane.launch.serverFailure == .agentNotInstalled {
                store.panePrograms.restart(pane)
            }
        }
    }

    /// Shows again in `pane` the agent that went on in `session` on the server of `store` while Drakkar was closed;
    /// when the server no longer runs the session, starts `start` there instead.
    ///
    /// A server that does not list its sessions, or a session that runs and cannot be shown, fails the start: a resume
    /// beside the agent still running there would write its transcript twice. Restart runs `start` then.
    func reattachServerAgent(
        in pane: PaneModel,
        to session: TerminalSessionID,
        or start: AgentStart?,
        of store: ProjectStore
    ) {
        pane.prepareForStart()
        guard let (_, client) = store.services.server, let terminals = store.services.serverTerminals, let start
        else {
            store.panePrograms.launch(pane, start: start)
            return
        }
        let agent = AgentOnServer(session: session, client: client, terminals: terminals, start: start)
        attach(pane, to: agent) { [weak store] in
            store?.panePrograms.launch(pane, start: start)
        }
    }

    func attach(_ pane: PaneModel, to agent: AgentOnServer, gone: @escaping () -> Void) {
        let (session, client, terminals, start) = (agent.session, agent.client, agent.terminals, agent.start)
        // Its session and its status are what the server's agents tell of it: no start of its own.
        pane.sessionID = start.runningSession
        pane.launch.awaitSession(of: start)
        pane.hasTranscript = start.goesOnConversation
        pane.isStarting = false
        let attempt = UUID()
        pane.launch.attempt = attempt
        let size = TerminalSize(grid: pane.terminalGrid)
        Task { [weak self] in
            let listed: Result<[TerminalSessionID], HostError>
            do throws(HostError) {
                listed = .success(try await client.call(.terminalList, Empty()).map(\.sessionId))
            } catch {
                serverAgentLog.error("The server did not list its sessions", error: error)
                listed = .failure(error)
            }
            // Re-check after await: the pane may have closed, or started its agent again, meanwhile.
            guard let self, self.runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt else { return }
            switch listed {
            case .failure(let error):
                cannotShow(pane, start: start, error)
                return
            case .success(let sessions) where !sessions.contains(session):
                gone()
                return
            case .success: break
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                guard self.runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt else {
                    return
                }
                // Its agent stops with it: Restart resumes the session alone.
                PanePrograms.close(session, on: client)
                cannotShow(pane, start: start, .offline)
                return
            }
            guard self.runs?.runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt else {
                await terminals.release(pane: pane.id)
                return
            }
            pane.serverSession = ServerSession(id: session, client: client)
            pane.command = command
            pane.generation += 1
            self.delegate?.scheduleSave()
        }
    }

    private func cannotShow(_ pane: PaneModel, start: AgentStart, _ error: HostError) {
        runs?.cannotLaunchAgent(in: pane, start: start)
        scratch.tab(of: pane)?.serverRefused(pane, ErrorText.of(error))
    }

    /// Ends the sessions on servers `panes` showed: they closed or run another process.
    func endServerSessions(of panes: [PaneModel]) {
        let terminals = services.serverTerminals
        for pane in panes {
            guard let session = pane.serverSession else { continue }
            pane.serverSession = nil
            let id = pane.id
            Task {
                await terminals?.release(pane: id)
                PanePrograms.close(session.id, on: session.client)
            }
        }
    }

    /// Ends the shells of servers' places and the hosts' logs open in windows of their own before the app quits, and
    /// the agents there no one has spoken to yet.
    ///
    /// A login shell nobody can reach again would run on there; so would an agent whose pane keeps no session to show
    /// again. Agents with a session go on, and the next launch shows them again. Waits at most ``shellEndLimit`` for
    /// the servers.
    func endServerShells() async {
        // What Scratch runs on servers ends with the app, as on this Mac: the next launch resumes the agents' sessions.
        let scratchSessions = scratch.panes.compactMap(\.serverSession)
        let sessions =
            (placeStores.flatMap { $0.tabs.flatMap(\.orderedPanes) } + serverPlaces.hostLogs.allPanes
            + serverPlaces.hostShells.allPanes)
            .filter { !$0.kind.isAgent || $0.persistedState.serverSession == nil }
            .compactMap(\.serverSession) + scratchSessions
        guard !sessions.isEmpty else { return }
        let ended = await TimeLimit.run(within: Self.shellEndLimit) { () async -> Bool in
            await withTaskGroup(of: Void.self) { group in
                for session in sessions {
                    group.addTask {
                        _ = try? await session.client.call(.terminalClose, TerminalCloseParams(sessionId: session.id))
                    }
                }
            }
            return true
        }
        if ended != true {
            serverAgentLog.error("Servers did not end all of \(sessions.count) shells before quit.")
        }
    }

    /// How long quitting waits for servers to end their shells.
    static let shellEndLimit = Duration.seconds(3)

    /// What tells the server `host` where the agents of its places' panes work through `client`, made anew for a new
    /// client of the host, such as after Connect again.
    func serverPlacements(of host: HostID, client: HostClient) -> AgentPlacements {
        if let told = serverPlacements[host], told.client === client { return told.placements }
        let placements = AgentPlacements(client: client)
        serverPlacements[host] = (client, placements)
        return placements
    }

    /// What tells the host of `pane` where its agent works: its server's for a pane of a server's place or a Scratch tab there.
    func placements(of pane: PaneModel) -> AgentPlacements {
        guard let (host, client) = server(of: pane) else { return agentPlacements }
        return serverPlacements(of: host, client: client)
    }

    func server(of pane: PaneModel) -> (id: HostID, client: HostClient)? {
        if let server = inboxPanes.server(of: pane) { return (server.host, server.client) }
        return scratch.tab(of: pane)?.server
            ?? delegate?.owner(of: pane)?.0.services.server.map { ($0.id, $0.client) }
    }

    func tellView(_ view: AgentViewParams, of pane: PaneModel, again: Bool) {
        placements(of: pane).tell(view, again: again)
    }

    func wasIdleEnd(of pane: PaneModel) async -> Bool {
        guard let client = server(of: pane)?.client else { return false }
        for await _ in await client.connections() {
            do throws(HostError) {
                return try await client.call(.agentIdleEnd, AgentIdleEndParams(agentID: pane.agentID)).isIdleEnd
            } catch .offline {
                continue
            } catch {
                serverAgentLog.error("The server did not tell how an agent ended", error: error)
                return false
            }
        }
        return false
    }

    /// Moves the panes of Scratch's tabs and the Inbox's on servers onto the client the link of their server keeps now.
    ///
    /// The link was replaced, as after the server was removed and added again, and the old client never connects
    /// again. Their surfaces stay and attach through the new one; a place's panes move with its store
    /// (``ProjectStore/take(_:)``).
    func moveServerPanesToCurrentClients() {
        var moved = false
        for tab in scratch.tabs {
            guard let server = tab.server, let pane = tab.pane,
                let client = machines.currentClient(of: server.host), client !== server.client
            else { continue }
            tab.server?.client = client
            move(pane, from: server.client, to: client, of: server.host)
            moved = true
        }
        for server in inboxPanes.serverPanes {
            guard let client = machines.currentClient(of: server.host), client !== server.client else { continue }
            inboxPanes.move(server.pane, to: client)
            move(server.pane, from: server.client, to: client, of: server.host)
            moved = true
        }
        // The server learns again through the new client where those agents work.
        if moved { placeServerAgents() }
    }

    /// Shows the session of `pane` through `client` in place of `old`, and its agent's hooks through it.
    private func move(_ pane: PaneModel, from old: HostClient, to client: HostClient, of host: HostID) {
        followServerAgents(of: host, client: client)
        pane.moveSession(from: old, to: client, terminals: services.serverTerminals)
    }

    /// Tells each server's host of the panes of its places it does not know where yet, and of those that closed.
    func placeServerAgents() {
        var byHost: [HostID: (client: HostClient, placements: [AgentPlacement])] = [:]
        for store in placeStores {
            guard let (host, client) = store.services.server else { continue }
            let placements = store.tabs.flatMap { tab in
                let workspace = store.agentWorkspace(of: tab)
                return tab.orderedPanes.map { AgentPlacement(agentID: $0.agentID, workspace: workspace) }
            }
            byHost[host, default: (client, [])].placements += placements
        }
        // The Inbox's sessions on servers belong to no project, and neither do the tabs of Scratch.
        for server in inboxPanes.serverPanes {
            let placement = AgentPlacement(agentID: server.pane.agentID, workspace: nil, inboxItem: server.item)
            byHost[server.host, default: (server.client, [])].placements.append(placement)
        }
        for tab in scratch.tabs {
            guard let server = tab.server, let pane = tab.pane else { continue }
            let placement = AgentPlacement(agentID: pane.agentID, workspace: nil)
            byHost[server.host, default: (server.client, [])].placements.append(placement)
        }
        for (host, told) in byHost { serverPlacements(of: host, client: told.client).update(told.placements) }
        // A server whose places hold no pane any more forgets the ones it was told of.
        for (host, told) in serverPlacements where byHost[host] == nil { told.placements.update([]) }
    }

    /// Follows the agents of the server `host` through `client`, once per client.
    ///
    /// Their hooks drive the panes of its places. A new client of the host, such as after Connect again, takes over
    /// from the one before.
    func followServerAgents(of host: HostID, client: HostClient) {
        guard let runs else { return }
        if let following = serverAgentFollowing[host], following.client === client { return }
        serverAgentFollowing[host]?.task.cancel()
        serverAgentFollowing[host] = (client, runs.followAgents(of: host, client: client))
    }
}

extension ServerAgents: ServerPlacesAgentsDelegate {}

extension AppStore: ServerAgentsDelegate {
    func saveWorkspaceSettings(_ save: AgentSettingsSave, of host: HostID) async -> AgentToolAnswer? {
        guard place(ofAgent: save.agentID)?.project.services.server?.id == host else { return nil }
        let broker = WorkspaceSettingsToolBroker(app: self, workspaces: AgentWorkspaceBroker(app: self))
        let result = await broker.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: save.arguments,
            agentID: save.agentID
        )
        return AgentToolAnswer(text: result.text, isError: result.isError)
    }
}
