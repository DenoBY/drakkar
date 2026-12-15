import DrakkarModel
import DrakkarServices
import Foundation

/// The tools in a folder of several repositories: its projects, and `add_workspace_project`.
extension AgentWorkspaceBroker {
    /// The names of the projects of `project` when it is a folder of several repositories, the root first
    /// when it is one; `nil` for a single repository.
    static func rootProjects(of project: ProjectStore) -> [String]? {
        let projects = project.repository.projects
        return projects.isEmpty ? nil : projects.map(\.name)
    }

    /// `add_workspace_project`: one more project of the folder in a workspace of the caller's project, as Add
    /// project in the workspace row's menu does.
    ///
    /// An agent in a workspace adds to its own and its child workspaces; the main checkout's agent to any
    /// workspace of the project. The user sees the same notice as for Add project.
    func addWorkspaceProject(_ arguments: [String: JSONValue], for info: AgentInfo) async -> MCPToolResult {
        let project = info.project
        guard let names = Self.rootProjects(of: project) else {
            return .error(
                "\(DrakkarMCPTools.addWorkspaceProject) is only for a project of several repositories; "
                    + "\(project.project.name) is one repository."
            )
        }
        let asked: AddWorkspaceProjectArguments
        switch AddWorkspaceProjectArguments.parse(arguments, rootProjects: names) {
        case .success(let parsed): asked = parsed
        case .failure(let error): return .error(error.message)
        }
        let workspace: WorkspaceModel
        let named: [String: JSONValue] = asked.workspace.map { ["workspace": .string($0)] } ?? [:]
        switch target(of: named, for: info, to: .addProject) {
        case .workspace(let found): workspace = found
        case .refused(let error): return error
        }
        let name = project.toolName(of: workspace)
        guard let group = project.workspaceGroup(of: workspace),
            let root = project.repository.projects.first(where: { $0.name == asked.project })
        else { return .error("\(name) is not a workspace of \(project.project.name)'s projects.") }
        if let member = group.member(of: root.path) {
            return .error(
                "\(asked.project) is in \(name) already, at \(WorkspaceEnvironment.path(of: member.worktree))."
            )
        }
        switch await project.addProject(root.path, to: workspace) {
        case .failure(let failure):
            return .error("\(asked.project) not added to \(name): \(failure.message)")
        case .success:
            let member = project.workspaceGroup(of: workspace)?.member(of: root.path)
            let path =
                member?.worktree ?? WorkspaceGroup.memberFolder(of: root.path, root: group.root, in: group.folder)
            var lines = [
                AddedProjectWords.added(
                    asked.project,
                    to: name,
                    at: path,
                    branch: group.branch,
                    base: member?.base,
                    isCaller: workspace === info.workspace
                )
            ]
            let run = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(path))?.setup
            lines.append(AddedProjectWords.setup(run, project: root.name))
            let after = project.workspaceGroup(of: workspace) ?? group
            if let neighbours = Self.neighboursLine(of: root, in: after, named: name, project: project) {
                lines.append(neighbours)
            }
            return MCPToolResult(text: lines.joined(separator: "\n"))
        }
    }

    /// The line naming the workspace's other projects whose setup ran before `root` was in it, and how to run
    /// one again that connects to it; `nil` when none has a setup.
    private static func neighboursLine(
        of root: RootProject,
        in group: WorkspaceGroup,
        named name: String,
        project: ProjectStore
    ) -> String? {
        let others = project.repository.projects.filter { other in
            guard !other.isRoot, other.path != root.path, group.member(of: other.path) != nil else { return false }
            return project.projectStore(at: other.path)?.workspaceSettings().setup != nil
        }
        return AddedProjectWords.neighbours(others.map(\.name), of: root.name, in: name)
    }

    /// Each project of a folder of several repositories with the store that reads its git: the folder's own
    /// for the root, a member's for the others; `nil` for a member not made yet.
    static func projectStores(of project: ProjectStore) -> [(project: RootProject, store: ProjectStore?)] {
        project.repository.projects.map { root in
            if root.isRoot { return (root, project) }
            let key = PathKey.normalized(root.path)
            return (root, project.members.first { PathKey.normalized($0.project.root) == key })
        }
    }

    /// The projects of a workspace of several repositories, as the instructions tell them: those it holds at their
    /// worktrees, the others at their main checkouts.
    static func groupProjects(of group: WorkspaceGroup, in project: ProjectStore) -> WorkspaceToolInstructions.Group {
        WorkspaceToolInstructions.Group(
            own: group.members.map { member in
                WorkspaceToolInstructions.Project(
                    name: member.project.standardizedFileURL.lastPathComponent,
                    path: member.worktree
                )
            },
            readOnly: project.projectsLeftOut(of: group).map { root in
                WorkspaceToolInstructions.Project(name: root.standardizedFileURL.lastPathComponent, path: root)
            }
        )
    }
}
