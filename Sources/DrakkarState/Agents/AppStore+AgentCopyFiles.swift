import DrakkarServices
import Foundation
import os

extension AppStore {
    private static let agentCopyLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Copies the copy list of the calling agent's project into the copy Drakkar's `worktree-create` hook
    /// just made for it, from the workspace the copy was made from, with that workspace's `.drakkar/`.
    ///
    /// The list is the one new workspaces of the project get, `.worktreeinclude` included; setup,
    /// teardown and ports stay with workspaces. A request from a pane Drakkar does not know, or for a
    /// folder that is not the hook's copy in that project, copies nothing; what fails goes to the log,
    /// and the copy goes on without it.
    func copyWorkspaceFiles(into request: AgentCopyRequest) async {
        let copy = request.copy.path(percentEncoded: false)
        guard let agentID = request.agentID, let place = place(ofAgent: agentID) else {
            Self.agentCopyLog.error("No copy list for \(copy, privacy: .private): the pane is not Drakkar's")
            return
        }
        let root = place.project.project.root
        // An empty list still copies the workspace's `.drakkar/`.
        let patterns = ProjectWorkspaceSettings.read(project: root, preferences: preferences(for: root)).copy
        do {
            let result = try await services.workspaceFiles.copyIntoAgentCopy(
                AgentCopyFiles(copy: request.copy, project: root, patterns: patterns)
            )
            for failure in result.failures {
                let (path, reason) = (failure.path, failure.reason)
                Self.agentCopyLog.error("Not copied into an agent's copy: \(path, privacy: .private): \(reason)")
            }
        } catch {
            Self.agentCopyLog.error(
                "No copy list for \(copy, privacy: .private): \(String(describing: error), privacy: .private)"
            )
        }
    }
}
