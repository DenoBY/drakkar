import DrakkarModel

@testable import DrakkarState

extension ChildWorkspaceRequest {
    init(task: String, name: String, type: String? = nil, base: ChildWorkspaceBase = .parent) {
        self.init(task: task, name: name, type: type, base: base, agent: .claude)
    }
}
