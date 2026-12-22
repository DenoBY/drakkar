import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol WorkspaceServiceEngine: AreaEngine {
    nonisolated var trash: EngineTrash { get }

    func delete(_ request: WorkspaceDeleteRequest) async -> DeleteAnswer
    func deleteNow(_ params: WorkspaceDeleteParams, origin: String) async -> DeleteDone
    func deleteFacts(_ request: WorkspaceDeleteRequest) async -> DeleteFactsAnswer
    func groupDeleteFacts(_ request: GroupDeleteRequest) async -> GroupDeleteFactsAnswer
    func groupDelete(_ params: GroupDeleteParams, origin: String) async -> GroupDeleteDone
    func mergeFacts(_ request: MergeRequest) async -> MergeFactsAnswer
    func merge(_ params: MergeParams, origin: String) async -> MergeDone
    func groupMergeFacts(_ request: GroupMergeRequest) async -> GroupMergeFactsAnswer
    func groupMerge(_ params: GroupMergeParams, origin: String) async -> GroupMergeDone
    func mergedChildren(_ request: MergedChildrenRequest) async -> MergedChildrenAnswer
    func trashPurged(_ purge: TrashPurge) async

    func clientScriptCame(_ request: ScriptRequest)
    func clientScript(_ request: ScriptRequest, running: Bool) async

    nonisolated func sweepTrash(of project: URL, layout: WorktreeLayout)
    func scheduleMergedChildren(laidOut project: URL)
    func linkFlowPlugins(ofProject project: URL)
}

extension HostEngine: WorkspaceServiceEngine {
    nonisolated var trash: EngineTrash { deleter.trash }
}
