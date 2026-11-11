import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import os

private nonisolated let serverAgentLog = Logger(subsystem: "dev.drakkar", category: "agents")

/// The agents of servers' places: the server's host launches each with its own Claude Code and files (`agent.run`) in
/// a session there, the pane's surface attaches to it, and the server's `agents` topic drives the pane's status.
extension AppStore {
    /// Starts the agent of `pane` in the server's place `store`: a new session when `start` is `nil`.
    func launchServerAgent(in pane: PaneModel, start: AgentStart?, of store: ProjectStore) {
        if case .request = start { pane.turn.launch(withPrompt: true) } else { pane.turn.launch(withPrompt: false) }
        if case .resume = start { pane.hasTranscript = true }
        agentStarts(in: pane)
        endServerSessions(of: [pane])
        pane.command = nil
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
            serverAgentLog.error("The server did not start the agent: \(String(describing: error))")
            if runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt {
                cannotLaunchAgent(in: pane, start: start)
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

    /// What tells the server `host` where the agents of its places' panes work, made on first use.
    func serverPlacements(of host: HostID, client: HostClient) -> AgentPlacements {
        if let placements = serverPlacements[host] { return placements }
        let placements = AgentPlacements(client: client)
        serverPlacements[host] = placements
        return placements
    }

    /// What tells the host of `pane` where its agent works: its server's for a pane of a server's place.
    func placements(of pane: PaneModel) -> AgentPlacements {
        guard let (store, _) = owner(of: pane), let (host, client) = store.services.server else {
            return agentPlacements
        }
        return serverPlacements(of: host, client: client)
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
        for (host, told) in byHost { serverPlacements(of: host, client: told.client).update(told.placements) }
        // A server whose places hold no pane any more forgets the ones it was told of.
        for (host, placements) in serverPlacements where byHost[host] == nil { placements.update([]) }
    }

    /// Follows the agents of the server `host` once: their hooks drive the panes of its places.
    func followServerAgents(of host: HostID, client: HostClient) {
        guard serverAgentFollowing[host] == nil else { return }
        serverAgentFollowing[host] = followAgents(of: host, client: client)
    }
}
