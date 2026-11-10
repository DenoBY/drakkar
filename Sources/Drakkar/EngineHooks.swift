import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation

/// This Mac's host as the hook server's receiver: the engine reads the agents' hooks and status lines in the order
/// the server queued them, as a server's daemon has it read its own, tells their events on its `agents` topic, fills
/// the agents' copies and runs the checks of their flows.
struct EngineHooks: HookReceiver {
    let engine: HostEngine

    func queueHook(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> AgentHookReading? {
        let read = engine.queueRead(HookRequest(route: .hook, agent: agent, agentID: agentID, body: [UInt8](body)))
        return {
            let receipt = await read.value(or: HookReceipt(answer: .empty))
            guard receipt.answer != .badRequest else { return nil }
            return AgentHookReading(
                events: receipt.events,
                reply: receipt.reply,
                output: receipt.answer.body.isEmpty ? nil : Data(receipt.answer.body)
            )
        }
    }

    func queueStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> Void {
        let read = engine.queueRead(
            HookRequest(route: .statusLine, agent: agent, agentID: agentID, body: [UInt8](body))
        )
        return { _ = await read.value(or: HookReceipt(answer: .empty)) }
    }

    func queueForget(session: String) {
        engine.queueForget(session: session)
    }

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        await engine.fillAgentCopy(post)
    }

    /// Runs the check of the flow line a hook posted to `/flow`; the hook server keeps the line's deadline and
    /// cancels it then.
    func flowCheck(_ request: FlowCheckRequest) async -> Data? {
        await engine.flowCheckReply(
            HookRequest(
                route: .flow,
                agent: request.agent,
                agentID: request.agentID,
                body: [UInt8](request.body),
                flow: FlowCheckCall(line: request.line, check: request.check, limit: nil)
            )
        )
    }

    /// Waits for the reports of the workspaces the agent in the pane `agentID` created, for its end of turn
    /// (`/reports`); cancelled once the hook's connection is gone.
    func waitForReports(ofAgent agentID: String) async -> WorkspaceReportAnswer? {
        guard let answer = await engine.waitForReports(ofAgent: agentID) else { return nil }
        return WorkspaceReportAnswer(text: answer.text, settle: answer.settle)
    }
}
