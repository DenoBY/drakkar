import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import os

private nonisolated let scratchServerLog = Logger(subsystem: "dev.drakkar", category: "agents")

/// The Scratch agent on a server: the server's host launches it with its own Claude Code and the clean profile of
/// Scratch (`agent.run`, ``AgentRunProfile/clean(permissionMode:)``) in its Scratch folder, the pane's surface attaches
/// to it, and the server's `agents` topic drives the pane's status.
extension AppStore {
    /// Starts `start` of the Scratch agent in `pane` on the server `host` through `client`.
    func launchScratchServerAgent(in pane: PaneModel, start: AgentStart, on host: HostID, client: HostClient) {
        if case .request = start { pane.turn.launch(withPrompt: true) } else { pane.turn.launch(withPrompt: false) }
        if case .resume = start { pane.hasTranscript = true }
        agentStarts(in: pane)
        // Known before the await below, as the start's own session.
        pane.sessionID = start.session.runningSession
        let attempt = UUID()
        pane.agentStartAttempt = attempt
        followServerAgents(of: host, client: client)
        Task { [weak self] in
            await self?.startScratchServerAgent(in: pane, start: start, on: host, client: client, attempt: attempt)
        }
    }

    private func startScratchServerAgent(
        in pane: PaneModel,
        start: AgentStart,
        on host: HostID,
        client: HostClient,
        attempt: UUID
    ) async {
        guard let terminals = services.serverTerminals else {
            cannotLaunchAgent(in: pane, start: start)
            return
        }
        let size = TerminalSize(grid: pane.terminalGrid)
        let placement = AgentPlacement(agentID: pane.agentID, workspace: nil)
        serverPlacements(of: host, client: client).started(placement)
        let params = AgentRunParams(
            agent: pane.kind,
            session: start.session,
            cwd: pane.directory.path(percentEncoded: false),
            environment: [:],
            size: size,
            placement: placement,
            profile: .clean(permissionMode: settings.scratch.permissionMode)
        )
        pane.unlaunchedStart = nil
        pane.agentMissing = nil
        let opened: TerminalSessionID
        do {
            guard case .session(let id) = try await client.call(.agentRun, params) else { throw HostError.internal }
            opened = id
        } catch {
            scratchServerLog.error("The server did not start the Scratch agent: \(String(describing: error))")
            if runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt {
                cannotLaunchAgent(in: pane, start: start)
                scratch.serverRefused(pane, (error as? HostError)?.words ?? String(describing: error))
            }
            return
        }
        // Re-check after await: the pane may have closed, or its agent started again, meanwhile.
        guard runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt,
            let command = await terminals.attach(pane: pane.id, to: opened, on: client, size: size)
        else {
            ProjectStore.close(opened, on: client)
            return
        }
        guard runningAgent(pane.agentID) != nil, pane.agentStartAttempt == attempt else {
            await terminals.release(pane: pane.id)
            ProjectStore.close(opened, on: client)
            return
        }
        pane.serverSession = ServerSession(id: opened, client: client)
        pane.command = command
        pane.generation += 1
    }
}
