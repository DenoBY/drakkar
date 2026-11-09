import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation

/// This Mac's host as the hook server's receiver: the engine reads the agents' hooks and status lines as a
/// server's daemon has it read its own, tells their events on its `agents` topic, and fills the agents' copies.
struct EngineHooks: HookReceiver {
    let engine: HostEngine

    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> AgentHookReading? {
        let receipt = await engine.readHook(
            HookRequest(route: .hook, agent: agent, agentID: agentID, body: [UInt8](body))
        )
        return receipt.answer == .badRequest ? nil : AgentHookReading(events: receipt.events, reply: receipt.reply)
    }

    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async {
        _ = await engine.readHook(HookRequest(route: .statusLine, agent: agent, agentID: agentID, body: [UInt8](body)))
    }

    func forget(session: String) async {
        await engine.forgetAgentSession(session)
    }

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        await engine.fillAgentCopy(post)
    }
}
