import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    func noteInBacklog(_ ended: DeleteEnded) {
        tools.backlog.note(ended, trash: deleter.trash, in: background)
    }

    func noteUndoneInBacklog(of project: URL, batch: UUID) async {
        await tools.backlog.noteUndone(batch, project: project)
    }

    func noteMergedInBacklog(of request: MergeRequest, into target: MergeTarget, commit: String?) async {
        await tools.backlog.noteMerged(request, into: target, commit: commit)
    }

    func noteMergedInBacklog(project: URL, workspace: URL, into target: MergeTarget, commit: String?) async {
        await tools.backlog.noteMerged(project: project, workspace: workspace, into: target, commit: commit)
    }

    func noteMergedInBacklog(of group: WorkspaceGroup, commit: String?) async {
        await tools.backlog.noteMerged(group, commit: commit)
    }

    func record(
        _ event: BacklogEvent,
        inBacklogOf project: String,
        listed: @escaping @Sendable (String) -> Bool
    ) async {
        await tools.backlog.record(event, inBacklogOf: project, listed: listed)
    }
}
