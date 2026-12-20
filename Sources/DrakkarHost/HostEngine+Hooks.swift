import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The intake of the agents' hooks: what the engine reads, it reads in the order the hooks' listener queued them
// (``HookOrder``).
extension HostEngine {
    /// Queues a request of an agent on this machine to its host's hook listener, at once as the listener read it
    /// whole: a hook or a status line is read, and its news told to the subscribers of `agents`, after every request
    /// queued before it (``HookOrder``); a copy into an agent's copy (``fillAgentCopy(_:)``), a wait for reports and the
    /// check of a flow line (``flowCheckAnswer(_:)``) wait on none.
    ///
    /// - Parameters:
    ///   - request: The request, its token checked.
    ///   - copyDeadline: How long a copy into an agent's copy may take before the answer is 202 and the copy stops.
    /// - Returns: The answer to the agent: 400 for a body that is not the route's; for a copy 200 once it is
    ///   filled, 404 when the engine did nothing for it, so its hook links the agent's files itself; for a flow check
    ///   the agent's JSON output, empty once the line's budget passed; for `/env` 404, as only the Mac's hook server
    ///   gives the shim's secrets.
    package nonisolated func queueHook(_ request: HookRequest, copyDeadline: Duration = AgentCopyPost.deadline)
        -> HookOrder.Pending<HookAnswer>
    {
        switch request.route {
        case .copy:
            return .now { await self.copy(request, within: copyDeadline) }
        case .reports:
            return .now { await self.reportsAnswer(to: request) }
        case .flow:
            return .now { await self.flowCheckAnswer(request) }
        case .mcp:
            return .now { await self.mcpAnswer(request) }
        case .env:
            return .now { .notFound }
        case .hook, .statusLine:
            let read = queueRead(request)
            return .now { await read.value(or: HookReceipt(answer: .empty)).answer }
        }
    }

    /// Queues a request as ``queueHook(_:copyDeadline:)`` does and waits for its answer.
    package func receiveHook(_ request: HookRequest, copyDeadline: Duration = AgentCopyPost.deadline) async
        -> HookAnswer
    {
        await queueHook(request, copyDeadline: copyDeadline).value(or: .empty)
    }

    /// Queues forgetting the session `session` after every request queued before (``forgetAgentSession(_:)``).
    package nonisolated func queueForget(session: String) {
        _ = hookOrder.enqueue { await self.forgetAgentSession(session) }
    }

    /// Queues forgetting the agent of the pane `agentID`, which closed, after every request queued before
    /// (``agentGone(_:)``): it no longer keeps the machine awake.
    nonisolated func queueForget(agent agentID: String) {
        _ = hookOrder.enqueue { await self.agentGone(agentID) }
    }

    /// Fills the agent's copy `request` names within `deadline` (``HookWaits/copy(_:within:fill:)``).
    private nonisolated func copy(_ request: HookRequest, within deadline: Duration) async -> HookAnswer {
        let status = await HookWaits.copy(request.body, within: deadline) { await self.fillAgentCopy($0) }
        return HookAnswer(status: status.code, body: [])
    }

    /// Queues a fact a client told about a pane's turn after every hook queued before it (``takeTold(_:)``), and lets
    /// the client's call answer.
    nonisolated func queueTold(_ told: ToldTurnFact) {
        _ = hookOrder.enqueue { await self.takeTold(told) }
        told.queued()
    }

    /// Queues a fact the engine's own wait or check found about the turn of the pane `agentID` after every hook queued
    /// before it: a hook read first may make it no longer hold.
    nonisolated func queueTake(_ fact: AgentTurnFact, of agentID: String) {
        _ = hookOrder.enqueue { await self.take(fact, of: agentID, origin: nil) }
    }

    /// Queues what a client played straight into its own store in place of an agent's hooks, as a test or a
    /// scenario's stand-in for an agent does, after every hook queued before it: the pane's turn and the machine's work
    /// take an event and the engine keeps a status line's usage, as for a hook it read, and tells neither: the client
    /// has them already.
    ///
    /// The notice an event brings is told, as for a hook.
    package nonisolated func queuePlayed(_ notice: AgentNotice) {
        _ = hookOrder.enqueue { await self.takePlayed(notice) }
    }

    /// Waits until every hook, fact and played notice queued before is taken, such as for a client that plays the
    /// registry after them.
    package nonisolated func waitForQueued() async {
        await hookOrder.enqueue {}.value(or: ())
    }

    private func takePlayed(_ notice: AgentNotice) {
        switch notice {
        case .event(let event):
            followWork(of: event)
            // The client has the event, not its notice.
            notify(of: event, from: followTurn(of: event))
        case .usage(let agentID, let usage): turns.noteUsage(usage, of: agentID)
        case .turn: break
        }
    }

    /// Queues the end of the start of an agent whose prompt did not come, after every hook queued before it.
    ///
    /// - Parameters:
    ///   - agentID: The agent's pane.
    ///   - launch: Which start of its program waited for the prompt.
    nonisolated func queuePromptLapse(of agentID: String, launch: Int) {
        _ = hookOrder.enqueue { await self.lapsePrompt(of: agentID, launch: launch) }
    }

    /// The workspace the client placed the agent pane `agentID` in, `nil` for a pane placed in none or not placed.
    package nonisolated func workspace(ofAgent agentID: String) -> AgentWorkspace? {
        places.workspace(of: agentID)
    }
}
