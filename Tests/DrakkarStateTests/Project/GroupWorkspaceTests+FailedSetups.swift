import DrakkarModel
import Foundation

@testable import DrakkarState

extension GroupWorkspaceTests {
    /// The lines on the projects of the workspace `model` of several repositories whose last setup failed, by the run
    /// log this Mac's host words its agent's instructions from: in the folder's order, none for one not run.
    @MainActor
    static func failedSetupLines(of model: WorkspaceModel, in root: ProjectStore) -> [String] {
        guard let group = root.groups.workspaceGroup(of: model) else { return [] }
        return root.repository.projects.compactMap { project in
            guard !project.isRoot, let worktree = group.member(of: project.path)?.worktree,
                let run = root.services.workspaceRuns.lastRuns(in: PathKey.normalized(worktree))?.setup,
                !run.succeeded, run.result != .notApproved
            else { return nil }
            return WorkspaceToolInstructions.failedSetupLine(of: project.name)
        }
    }
}
