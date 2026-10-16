import DrakkarCore
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    static let creationOff = "Creating workspaces is turned off in Drakkar Settings."

    /// `create_workspaces`: one child workspace of the caller's per task, all at once.
    ///
    /// The text is a JSON array with one object per task, in the order given; when the caller's folder
    /// holds uncommitted changes a line after it says the new workspaces start without them.
    func createWorkspaces(_ arguments: [String: LSPAny], for info: AgentInfo) async -> MCPToolResult {
        guard app?.settings.agentsCanCreateWorkspaces ?? false else { return .error(Self.creationOff) }
        let tasks: [WorkspaceTaskArguments]
        switch WorkspaceTaskArguments.parse(arguments) {
        case .success(let parsed): tasks = parsed
        case .failure(let error): return .error(error.message)
        }
        let project = info.project
        let parent = info.workspace
        let fromParent = tasks.contains { $0.base == .parent }
        let leftBehind = fromParent ? await uncommittedNote(of: parent, in: project) : nil
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: tasks.map(Self.request(from:)),
            asker: info.tab
        )
        let entries = results.map { entry(of: $0, caller: project) }
        var text = Self.text(of: .array(entries))
        let made = results.contains { (try? $0.get()) != nil }
        if made, let leftBehind { text += "\n" + leftBehind }
        return MCPToolResult(text: text, isError: !made)
    }

    private static func request(from task: WorkspaceTaskArguments) -> ChildWorkspaceRequest {
        let base: ChildWorkspaceBase =
            switch task.base {
            case .parent: .parent
            case .main: .main
            case .ref(let ref): .ref(ref)
            }
        return ChildWorkspaceRequest(
            task: task.task,
            name: task.name,
            type: task.type,
            base: base,
            alsoIn: task.alsoIn,
            repos: task.repos
        )
    }

    /// One task's object: `{workspace, name, branch, path, status, project?, linked?}`, or
    /// `{status: failed, error}`.
    private func entry(of result: ChildWorkspaceResult, caller: ProjectStore) -> LSPAny {
        switch result {
        case .failure(let failure):
            return ["status": "failed", "error": .string(failure.message)]
        case .success(let child):
            let store = app?.projects.first { $0.workspaces.contains { $0 === child.workspace } }
            var object: [String: LSPAny] = [
                "workspace": .string(store.map { id(of: child.workspace, in: $0) } ?? child.workspace.folderName),
                "name": .string(child.name),
                "branch": .string(child.branch),
                "path": .string(WorkspaceEnvironment.path(of: child.workspace.path)),
                "status": .string(Self.status(of: child, in: store)),
            ]
            // A task for only the other repository of a linked parent is made in that project.
            if let store, store !== caller { object["project"] = .string(store.project.name) }
            if !child.linkedPaths.isEmpty {
                object["linked"] = .array(child.linkedPaths.map { .string(WorkspaceEnvironment.path(of: $0)) })
            }
            return .object(object)
        }
    }

    /// `created`, `setting_up`, `waiting_for_setup_approval` or `setup_failed`.
    private static func status(of child: ChildWorkspace, in store: ProjectStore?) -> String {
        switch child.stage {
        case .waitingForSetupApproval: return "waiting_for_setup_approval"
        case .setupFailed: return "setup_failed"
        case .agentStarted:
            switch store?.setupStatus(at: child.workspace.path) {
            case .skipped(let setup) where setup.isRunning: return "setting_up"
            case .failed(let failure) where failure.isRunning: return "setting_up"
            default: return "created"
            }
        }
    }

    /// The line that says the new workspaces leave the uncommitted changes of `parent` behind, `nil`
    /// when it has none or git cannot tell.
    private func uncommittedNote(of parent: WorkspaceModel, in project: ProjectStore) async -> String? {
        let inside = project.inventory.map { project.nested(in: $0, of: parent.path) } ?? []
        guard let status = try? await project.services.git.status(in: parent.path).excluding(nested: inside),
            !status.changes.isEmpty, let head = status.head
        else { return nil }
        let paths = status.changes.map(\.path)
        let shown = paths.prefix(Self.listedFiles).joined(separator: ", ") + (paths.count > Self.listedFiles ? "…" : "")
        let files = paths.count == 1 ? "1 file" : "\(paths.count) files"
        return "\(id(of: parent, in: project)) had uncommitted changes in \(files) (\(shown)); new workspaces start "
            + "from commit \(head.prefix(7)) and don't include them."
    }

    private static let listedFiles = 3
}
