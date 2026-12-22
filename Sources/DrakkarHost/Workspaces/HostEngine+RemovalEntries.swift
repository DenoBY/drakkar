import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// How long a Delete waits for the clients to retire the tabs of its folders before they go anyway: renaming a
    /// folder works with live processes in it.
    package static let retireWait = Duration.seconds(10)

    /// What the engine's Merge reads and checks with.
    var merger: WorkspaceMerger { WorkspaceMerger(deleter: deleter) }

    func delete(_ request: WorkspaceDeleteRequest) async -> DeleteAnswer {
        await removals.delete(request, on: self)
    }

    func deleteNow(_ params: WorkspaceDeleteParams, origin: String) async -> DeleteDone {
        await removals.deleteNow(params, origin: origin, on: self)
    }

    func deleteFacts(_ request: WorkspaceDeleteRequest) async -> DeleteFactsAnswer {
        await removals.deleteFacts(request, on: self)
    }

    func groupDeleteFacts(_ request: GroupDeleteRequest) async -> GroupDeleteFactsAnswer {
        await removals.groupDeleteFacts(request, on: self)
    }

    func groupDelete(_ params: GroupDeleteParams, origin: String) async -> GroupDeleteDone {
        await removals.groupDelete(params, origin: origin, on: self)
    }

    func mergeFacts(_ request: MergeRequest) async -> MergeFactsAnswer {
        await removals.mergeFacts(request, on: self)
    }

    func merge(_ params: MergeParams, origin: String) async -> MergeDone {
        await removals.merge(params, origin: origin, on: self)
    }

    func groupMergeFacts(_ request: GroupMergeRequest) async -> GroupMergeFactsAnswer {
        await removals.groupMergeFacts(request, on: self)
    }

    func groupMerge(_ params: GroupMergeParams, origin: String) async -> GroupMergeDone {
        await removals.groupMerge(params, origin: origin, on: self)
    }

    func mergedChildren(_ request: MergedChildrenRequest) async -> MergedChildrenAnswer {
        await removals.mergedChildren(request, on: self)
    }

    func scheduleMergedChildren(laidOut project: URL) {
        removals.scheduleMergedChildren(laidOut: project, on: self)
    }

    /// Sweeps the trash of the project laid out, the first time this run lays it out and then now and then
    /// (``EngineTrash/sweepOnLayout(root:project:now:)``): a server has no window that asks.
    nonisolated func sweepTrash(of project: URL, layout: WorktreeLayout) {
        let trash = deleter.trash
        background.run { await trash.sweepOnLayout(root: layout.root, project: project) }
    }

    func trashPurged(_ purge: TrashPurge) async {
        await removals.trashPurged(purge, on: self)
    }
}
