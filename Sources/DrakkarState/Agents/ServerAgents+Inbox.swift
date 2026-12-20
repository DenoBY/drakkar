import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

private nonisolated let inboxServerLog = DrakkarLog(.agents)

/// `Continue in terminal` of a server's Inbox item: the server's host checks the item and starts its run's session
/// there with what the run had (`agent.run`, ``AgentRunProfile/automationSession(item:)``), and the pane's surface
/// attaches to it; the server's `agents` topic drives the pane's status.
extension ServerAgents {
    /// Starts the session of the Inbox item `item` on the server `host` in `pane`.
    ///
    /// - Parameters:
    ///   - pane: The Inbox's pane of the item.
    ///   - item: The item.
    ///   - session: The session of its run.
    ///   - host: The server.
    ///   - client: The client of its host.
    func launchInboxServerAgent(in pane: PaneModel, item: UUID, session: String, on host: HostID, client: HostClient) {
        pane.turn.launch(withPrompt: false)
        pane.hasTranscript = true
        pane.sessionID = session
        delegate?.agentStarts(in: pane)
        let attempt = UUID()
        pane.agentStartAttempt = attempt
        followServerAgents(of: host, client: client)
        let server = InboxServerPane(pane: pane, host: host, client: client)
        Task { [weak self] in
            await self?.startInboxServerAgent(on: server, item: item, session: session, attempt: attempt)
        }
    }

    private func startInboxServerAgent(on server: InboxServerPane, item: UUID, session: String, attempt: UUID) async {
        let pane = server.pane
        let host = server.host
        let client = server.client
        let start = AgentStart.resume(sessionID: session)
        guard let terminals = services.serverTerminals else {
            delegate?.cannotLaunchAgent(in: pane, start: start)
            return
        }
        let size = TerminalSize(grid: pane.terminalGrid)
        let placement = AgentPlacement(agentID: pane.agentID, workspace: nil)
        serverPlacements(of: host, client: client).started(placement)
        let params = AgentRunParams(
            agent: pane.kind,
            session: .resume(sessionID: session),
            cwd: pane.directory.path(percentEncoded: false),
            environment: [:],
            size: size,
            placement: placement,
            profile: .automationSession(item: item)
        )
        let opened: TerminalSessionID
        do {
            guard case .session(let id) = try await client.call(.agentRun, params) else { throw HostError.internal }
            opened = id
        } catch {
            inboxServerLog.error("The server did not start an Inbox session", error: error)
            if delegate?.runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt {
                delegate?.cannotLaunchAgent(in: pane, start: start)
            }
            return
        }
        // Re-check after await: the pane may have closed, or its agent started again, meanwhile.
        guard delegate?.runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt,
            let command = await terminals.attach(pane: pane.id, to: opened, on: client, size: size)
        else {
            PanePrograms.close(opened, on: client)
            return
        }
        guard delegate?.runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt else {
            await terminals.release(pane: pane.id)
            PanePrograms.close(opened, on: client)
            return
        }
        pane.serverSession = ServerSession(id: opened, client: client)
        pane.command = command
        pane.generation += 1
    }
}
