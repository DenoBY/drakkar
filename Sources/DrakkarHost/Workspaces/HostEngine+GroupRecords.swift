import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    /// Keeps the record of a workspace the engine made and tells the clients.
    func keepGroup(_ group: WorkspaceGroup) async {
        await groups.apply(WorkspaceGroupsChange(put: [group]))
        publish(.changed(.workspaces, kind: WorkspaceGroupStore.changeKind, origin: nil), key: group.id.uuidString)
    }
}
