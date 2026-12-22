import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    /// Keeps the record of a workspace the engine made and tells the clients.
    func keepGroup(_ group: WorkspaceGroup) async {
        await groups.apply(WorkspaceGroupsChange(put: [group]))
        publish(.changed(.workspaces, kind: Self.groupsChangeKind, origin: nil), key: group.id.uuidString)
    }

    /// The kind of the event that tells the clients the records of workspaces of several repositories changed.
    static let groupsChangeKind = WorkspaceCall.groupsChange(change: WorkspaceGroupsChange()).method
}
