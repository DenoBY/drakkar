import DrakkarModel
import DrakkarProtocol
import Foundation

// Drakkar's tools this Mac's host answers for the agents of the window's projects (`agent.tool`), as a server's host
// answers its agents with no Mac: the window asks it once the host knows where every pane is, and tells the user
// what the agent changed.
extension AppStore {
    /// Asks this Mac's host to run `tool` for the agent of the pane `agentID`, after the host learned where every pane
    /// is now: it knows the caller only by where it placed its pane.
    ///
    /// - Returns: The host's answer, or why there is none: `outcomeUnknown` when it may have run.
    func runInHost(_ tool: String, arguments: [String: JSONValue], agentID: String) async
        -> Result<AgentToolAnswer, HostError>
    {
        placeAgents()
        do {
            return .success(
                try await agentPlacements.tool(AgentToolParams(agentID: agentID, tool: tool, arguments: arguments))
            )
        } catch let error as HostError {
            return .failure(error)
        } catch {
            // The window's calls ended: the call never went out.
            return .failure(.cancelled)
        }
    }

    /// What the agent reads when this Mac's host did not answer its tool: a lost answer is no refusal, as the tool may
    /// have run.
    ///
    /// - Parameters:
    ///   - tool: The tool.
    ///   - error: Why there is no answer.
    ///   - check: The tool that shows whether it ran.
    /// - Returns: One sentence for the agent.
    static func hostToolFailure(_ tool: String, _ error: HostError, check: String) -> String {
        guard error == .outcomeUnknown else {
            return "Drakkar's host did not run \(tool): \(HostErrorText.sentence(error))"
        }
        return "Whether \(tool) went through is unknown: Drakkar's host did not say. Check it with \(check)."
    }
}
