import DrakkarModel
import DrakkarProtocol
import Foundation

private let log = DrakkarLog(.agents)

// The reports of the workspaces an agent created are this Mac's host's: it makes them as each one's work ends or
// pauses, wakes the agent's end of turn with them (`/reports`) and tells a session it starts again what it missed.
extension AgentRuns {
    /// True while the end of turn of the agent in `pane` waits for reports of the workspaces it created, as this Mac's
    /// host told (`reportWaitOpened`).
    package func waitsForReports(_ pane: PaneModel) -> Bool {
        pane.turn.hold.waitOpen
    }

    func hand(_ text: String, to pane: PaneModel) async -> Bool {
        do {
            let params = AgentHandParams(agentID: pane.agentID, text: text)
            let client = serverAgents.server(of: pane)?.client ?? machines.thisMac.client
            return try await client.call(.agentHand, params).isTaken
        } catch {
            log.error("The host of an agent handed it no text", error: error)
            return false
        }
    }

    /// The last report of `workspace`, `nil` before its work first ended or paused, or when this Mac's host cannot be
    /// asked; shown to `caller`, it counts as given when `caller` is the agent that created the workspace.
    func readReport(of workspace: WorkspaceModel, by caller: PaneModel) async -> WorkspaceReport? {
        let params = AgentReportParams(workspace: workspace.path.path(percentEncoded: false), agentID: caller.agentID)
        do {
            return try await machines.thisMac.client.call(.agentReport, params).report
        } catch {
            log.error("This Mac's host gave no report of a workspace", error: error)
            return nil
        }
    }
}
