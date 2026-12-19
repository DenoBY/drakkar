import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

private nonisolated let serverAgentLog = DrakkarLog(.agents)

/// The agents of servers' places: the server's host launches each with its own Claude Code and files (`agent.run`) in
/// a session there, the pane's surface attaches to it, and the server's `agents` topic drives the pane's status.
extension AppStore {
    /// Starts the agent of `pane` in the server's place `store`: a new session when `start` is `nil`.
    func launchServerAgent(in pane: PaneModel, start: AgentStart?, of store: ProjectStore) {
        if case .request = start { pane.turn.launch(withPrompt: true) } else { pane.turn.launch(withPrompt: false) }
        if case .resume = start { pane.hasTranscript = true }
        if start?.goesOnConversation != true { pane.forgetSessionName() }
        agentStarts(in: pane)
        endServerSessions(of: [pane])
        pane.command = nil
        pane.serverStartFailure = nil
        pane.startFailure = nil
        let start = start ?? .new(sessionID: UUID())
        // Known before the await below, as the start's own session.
        pane.sessionID = start.session.runningSession
        // A start begun meanwhile, such as a Restart, takes the pane: this one's answer is dropped then.
        let attempt = UUID()
        pane.agentStartAttempt = attempt
        Task { [weak self] in
            await self?.startServerAgent(in: pane, start: start, of: store, attempt: attempt)
        }
    }

    private func startServerAgent(in pane: PaneModel, start: AgentStart, of store: ProjectStore, attempt: UUID) async {
        guard let (host, client) = store.services.server, let terminals = store.services.serverTerminals,
            let tab = store.tab(of: pane)
        else {
            cannotLaunchAgent(in: pane, start: start)
            return
        }
        let size = TerminalSize(grid: pane.terminalGrid)
        let placement = AgentPlacement(agentID: pane.agentID, workspace: store.agentWorkspace(of: tab))
        let params = AgentRunParams(
            agent: pane.kind,
            session: start.session,
            cwd: pane.directory.path(percentEncoded: false),
            environment: store.workspaceEnvironment(of: tab),
            size: size,
            placement: placement
        )
        serverPlacements(of: host, client: client).started(placement)
        pane.unlaunchedStart = nil
        pane.agentMissing = nil
        let session: TerminalSessionID
        do {
            guard case .session(let opened) = try await client.call(.agentRun, params) else {
                throw HostError.internal
            }
            session = opened
        } catch {
            serverAgentLog.error("The server did not start the agent", error: error)
            if runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt {
                cannotLaunchAgent(in: pane, start: start)
                // Its strip says why, as the server told it, with Retry and the way to fix it.
                let failure = (error as? HostError).map(ServerStartFailure.init) ?? .refused(ErrorText.of(error))
                store.paneDidNotStart(pane, onServer: failure)
            }
            return
        }
        // Re-check after await: the pane may have been closed, or its agent started again, meanwhile.
        guard runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt else {
            ProjectStore.close(session, on: client)
            return
        }
        guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
            ProjectStore.close(session, on: client)
            if runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt {
                cannotLaunchAgent(in: pane, start: start)
            }
            return
        }
        guard runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt else {
            await terminals.release(pane: pane.id)
            ProjectStore.close(session, on: client)
            return
        }
        pane.serverSession = ServerSession(id: session, client: client)
        pane.command = command
        pane.generation += 1
        scheduleSave()
    }

    /// Starts again the agents of the places on the server `host` whose start failed for want of the agent's program,
    /// once its setup installed it.
    package func startAgentsThatLackedTheirProgram(on host: HostID) {
        for store in placeStores where store.services.server?.id == host {
            for pane in store.tabs.flatMap(\.orderedPanes) where pane.serverStartFailure == .agentNotInstalled {
                store.restart(pane)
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
        guard let (_, client) = store.services.server, let terminals = store.services.serverTerminals,
            case .resume(let id) = start
        else {
            store.launch(pane, start: start)
            return
        }
        // Its session and its status are what the server's agents tell of it: no start of its own.
        pane.sessionID = id
        pane.hasTranscript = true
        pane.isStarting = false
        let attempt = UUID()
        pane.agentStartAttempt = attempt
        let size = TerminalSize(grid: pane.terminalGrid)
        Task { [weak self, weak store] in
            let listed: [TerminalSessionID]?
            do {
                listed = try await client.call(.terminalList, Empty()).map(\.sessionId)
            } catch {
                serverAgentLog.error("The server did not list its sessions", error: error)
                listed = nil
            }
            // Re-check after await: the pane may have closed, or started its agent again, meanwhile.
            guard let self, let store, self.runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt
            else { return }
            guard let listed else {
                self.cannotLaunchAgent(in: pane, start: .resume(sessionID: id))
                return
            }
            guard listed.contains(session) else {
                store.launch(pane, start: start)
                return
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                guard self.runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt else { return }
                // Its agent stops with it: Restart resumes the session alone.
                ProjectStore.close(session, on: client)
                self.cannotLaunchAgent(in: pane, start: .resume(sessionID: id))
                return
            }
            guard self.runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt else {
                await terminals.release(pane: pane.id)
                return
            }
            pane.serverSession = ServerSession(id: session, client: client)
            pane.command = command
            pane.generation += 1
            self.scheduleSave()
        }
    }

    /// Ends the shells of servers' places and the hosts' logs open in windows of their own before the app quits, and
    /// the agents there no one has spoken to yet.
    ///
    /// A login shell nobody can reach again would run on there; so would an agent whose pane keeps no session to show
    /// again. Agents with a session go on, and the next launch shows them again. Waits at most ``shellEndLimit`` for
    /// the servers.
    func endServerShells() async {
        // The Scratch agent of a server ends with the app, as this Mac's does: the next launch resumes its session.
        let scratchSession = scratch.server != nil ? scratch.pane?.serverSession : nil
        let sessions =
            (placeStores.flatMap { $0.tabs.flatMap(\.orderedPanes) } + hostLogs.allPanes + hostShells.allPanes)
            .filter { !$0.kind.isAgent || $0.persistedState.serverSession == nil }
            .compactMap(\.serverSession) + (scratchSession.map { [$0] } ?? [])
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

    /// What tells the host of `pane` where its agent works: its server's for a pane of a server's place.
    func placements(of pane: PaneModel) -> AgentPlacements {
        guard let (store, _) = owner(of: pane), let (host, client) = store.services.server else {
            return agentPlacements
        }
        return serverPlacements(of: host, client: client)
    }

    /// Moves the Scratch agent's and the Inbox's panes on servers onto the client the link of their server keeps now.
    ///
    /// The link was replaced, as after the server was removed and added again, and the old client never connects
    /// again. Their surfaces stay and attach through the new one; a place's panes move with its store
    /// (``ProjectStore/take(_:)``).
    func moveServerPanesToCurrentClients() {
        var moved = false
        if let server = scratch.server, let pane = scratch.pane,
            let client = currentClient(of: server.host), client !== server.client
        {
            scratch.serverMoved(to: client)
            move(pane, from: server.client, to: client, of: server.host)
            moved = true
        }
        for server in inboxPanes.serverPanes {
            guard let client = currentClient(of: server.host), client !== server.client else { continue }
            inboxPanes.move(server.pane, to: client)
            move(server.pane, from: server.client, to: client, of: server.host)
            moved = true
        }
        // The server learns again through the new client where those agents work.
        if moved { placeServerAgents() }
    }

    /// The client the link of the server `host` keeps now; `nil` for a server not in the list.
    private func currentClient(of host: HostID) -> HostClient? {
        machines.serverName(of: host).flatMap { machines.link(of: $0) }?.client
    }

    /// Shows the session of `pane` through `client` in place of `old`, and its agent's hooks through it.
    private func move(_ pane: PaneModel, from old: HostClient, to client: HostClient, of host: HostID) {
        followServerAgents(of: host, client: client)
        guard pane.serverSession?.client === old else { return }
        pane.serverSession?.client = client
        let (terminals, id) = (services.serverTerminals, pane.id)
        Task { await terminals?.move(pane: id, to: client) }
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
        // The Inbox's sessions on servers belong to no project, and neither does the Scratch agent.
        for server in inboxPanes.serverPanes {
            let placement = AgentPlacement(agentID: server.pane.agentID, workspace: nil)
            byHost[server.host, default: (server.client, [])].placements.append(placement)
        }
        if let server = scratch.server, let pane = scratch.pane {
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
        if let following = serverAgentFollowing[host], following.client === client { return }
        serverAgentFollowing[host]?.task.cancel()
        serverAgentFollowing[host] = (client, followAgents(of: host, client: client))
    }
}
