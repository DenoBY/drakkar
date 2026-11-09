import DrakkarModel
import DrakkarServices
import Foundation
import os

extension AppStore {
    private static let agentCopyLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Links the synced files of the calling agent's project into the copy Drakkar's `worktree-create`
    /// hook made or reused for it, and copies the copied files into a new one, from the workspace the copy
    /// was made from, with that workspace's `.drakkar/workspace/`.
    ///
    /// The lists are the ones new workspaces of the project get, `.worktreeinclude` included, and as there
    /// what git sees of a copied line waiting for Allow stays out; setup, teardown and ports stay with
    /// workspaces. What fails goes to the log, and the copy goes on without it.
    ///
    /// - Returns: False, nothing done, for a pane Drakkar does not know, a folder that is not the hook's
    ///   copy in that project, or synced files that could not be linked: the hook then links the agent's
    ///   own files itself.
    func copyWorkspaceFiles(into request: AgentCopyRequest) async -> Bool {
        let copy = request.copy.path(percentEncoded: false)
        guard let agentID = request.agentID, let place = place(ofAgent: agentID) else {
            Self.agentCopyLog.error("No copy list for \(copy, privacy: .private): the pane is not Drakkar's")
            return false
        }
        // A project's copy in the copy of a workspace of several repositories is named after its project.
        let member = place.project.members.first { $0.project.root.lastPathComponent == request.copy.lastPathComponent }
        let root = (member ?? place.project).project.root
        let preferences = preferences(for: root)
        let settings: ProjectWorkspaceSettings
        do {
            let files = try await services.workspaceSettings.files(
                of: root,
                copyListFiles: services.agents.copyListFiles
            )
            settings = ProjectWorkspaceSettings.read(files, preferences: preferences, agents: services.agents)
        } catch {
            Self.agentCopyLog.error("No copy list for \(copy, privacy: .private): \(String(describing: error))")
            return false
        }
        do {
            // An empty list still copies the workspace's `.drakkar/workspace/`.
            let result = try await services.workspaceFiles.copyIntoAgentCopy(
                AgentCopyFiles(
                    copy: request.copy,
                    project: root,
                    patterns: settings.copy,
                    synced: settings.syncedRoots,
                    marked: settings.markedCopyLines(preferences.pendingLines),
                    reused: request.reused
                )
            )
            for failure in result.failures {
                let (path, reason) = (failure.path, failure.reason)
                Self.agentCopyLog.error("Not copied into an agent's copy: \(path, privacy: .private): \(reason)")
            }
            return true
        } catch {
            Self.agentCopyLog.error(
                "No copy list for \(copy, privacy: .private): \(String(describing: error), privacy: .private)"
            )
            return false
        }
    }
}
