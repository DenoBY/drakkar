import DrakkarModel
import DrakkarProtocol

protocol ToolProjectEngine: AreaEngine {
    var deleter: WorkspaceDeleter { get }
    var preferences: PreferencesStore { get }
    nonisolated var lists: WorkspaceLists { get }
    nonisolated var groups: WorkspaceGroupStore { get }
    nonisolated var editScopes: EditScopes { get }
}

extension HostEngine: ToolProjectEngine {}
