import DrakkarModel
import DrakkarProtocol
import Foundation

extension WindowApplies {
    func toldDelete(_ tell: WindowAsk.TellDelete, in app: any WindowAppliesApp) async
        -> Outcome
    {
        guard let project = app.appWindows.projectOrMember(at: tell.project), let review = project.openReview(),
            let workspace = project.workspace(spelledAnyWay: tell.workspace), !workspace.isMain
        else { return .deleteOfWorkspaceNotShown(branch: app.settings.defaultBranchChoice) }
        let group = project.groups.workspaceGroup(of: workspace)
        do {
            let request: WindowAnswer.ToldDelete.Request =
                if let group {
                    .group(try await review.groupFinish.groupDeleteRequest(of: workspace, group: group, caller: ""))
                } else {
                    .workspace(try await review.finish.deleteRequest(of: workspace, caller: ""))
                }
            let folders = [workspace.path] + (group?.members.map(\.worktree) ?? [])
            return .deleteTold(
                WindowAnswer.ToldDelete(
                    request: request,
                    hold: hold(of: workspace, folders: folders, group: group?.id, in: project)
                )
            )
        } catch {
            Self.log.error("Reading a workspace for its Delete on a device failed", error: error)
            return .deleteNotTold(ErrorText.of(error))
        }
    }

    private func hold(of workspace: WorkspaceModel, folders: [URL], group: UUID?, in project: ProjectStore)
        -> WorkspaceHold?
    {
        for check: RemovalChecks in [.reviewBusy, .finishing, .running, .unsaved] {
            let hold = project.removals.removalHold(of: workspace, folders: folders, group: group, checking: check)
            // The device shows the setups that run there: Delete stops them.
            if let hold, hold != .setupRunning { return hold }
        }
        return nil
    }
}
