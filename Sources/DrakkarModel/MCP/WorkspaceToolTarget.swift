// The rule of who may merge, delete or add projects to which workspace: one rule for the Mac's window, over its models,
// and the engine, over its lists.

/// Why a workspace tool does not act, in the words the agent reads.
package struct WorkspaceToolRefusal: Error, Sendable, Hashable {
    package let message: String

    package init(message: String) {
        self.message = message
    }
}

extension WorkspaceToolAction {
    /// A project's workspaces as the rule of who may act on which reads them.
    package struct Places<Workspace> {
        /// The project's name, as refusals name it.
        package var project: String
        /// The main checkout and the workspaces that go by a name in the tools, ignoring case.
        package var find: (String) -> [Workspace]
        /// A workspace as refusals name it.
        package var named: (Workspace) -> Named
        package var isMain: (Workspace) -> Bool
        /// True when both are the same workspace.
        package var isSame: (Workspace, Workspace) -> Bool
        /// The workspace a workspace merges into while it is listed; `nil` for one made from the main checkout or whose
        /// parent is gone, and for a worktree that is no workspace.
        package var parent: (Workspace) -> Workspace?

        package init(
            project: String,
            find: @escaping (String) -> [Workspace],
            named: @escaping (Workspace) -> Named,
            isMain: @escaping (Workspace) -> Bool,
            isSame: @escaping (Workspace, Workspace) -> Bool,
            parent: @escaping (Workspace) -> Workspace?
        ) {
            self.project = project
            self.find = find
            self.named = named
            self.isMain = isMain
            self.isSame = isSame
            self.parent = parent
        }
    }

    /// The workspace of `places`, the main checkout included, that goes by `name` in the tools; the refusal when none or
    /// several do.
    package static func lookUp<Workspace>(_ name: String, in places: Places<Workspace>)
        -> Result<Workspace, WorkspaceToolRefusal>
    {
        let found = places.find(name)
        switch found.count {
        case 0: return .failure(WorkspaceToolRefusal(message: notFound(name, in: places.project)))
        case 1: return .success(found[0])
        default:
            let listed = found.map(places.named)
            return .failure(WorkspaceToolRefusal(message: ambiguity(of: name, among: listed, in: places.project)))
        }
    }

    /// The workspace `arguments` name, the caller's own when they name none, once `caller` may take this action on it:
    /// an agent in a workspace its own and its child workspaces, the main checkout's agent any workspace of the project.
    package func target<Workspace>(
        of arguments: [String: JSONValue],
        from caller: Workspace,
        in places: Places<Workspace>
    ) -> Result<Workspace, WorkspaceToolRefusal> {
        let name = arguments["workspace"]?.stringValue?.trimming(.whitespaces) ?? ""
        let workspace: Workspace
        if name.isEmpty {
            guard !places.isMain(caller) else { return .failure(WorkspaceToolRefusal(message: Self.requiredInMain)) }
            workspace = caller
        } else {
            switch Self.lookUp(name, in: places) {
            case .success(let found): workspace = found
            case .failure(let refusal): return .failure(refusal)
            }
        }
        guard !places.isMain(workspace) else { return .failure(WorkspaceToolRefusal(message: mainRefusal)) }
        guard
            places.isMain(caller) || places.isSame(workspace, caller)
                || places.parent(workspace).map({ places.isSame($0, caller) }) == true
        else {
            return .failure(WorkspaceToolRefusal(message: notYours(from: places.named(caller).name)))
        }
        return .success(workspace)
    }
}
