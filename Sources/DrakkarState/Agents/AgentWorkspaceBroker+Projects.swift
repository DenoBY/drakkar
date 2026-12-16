import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The tools in a folder of several repositories: its projects, and the project `add_workspace_project` adds, which
/// this Mac's host decides on.
extension AgentWorkspaceBroker {
    /// The names of the projects of `project` when it is a folder of several repositories, the root first
    /// when it is one; `nil` for a single repository.
    static func rootProjects(of project: ProjectStore) -> [String]? {
        let projects = project.repository.projects
        return projects.isEmpty ? nil : projects.map(\.name)
    }

    /// Adds the project `add` names to the workspace it names, as Add project of the workspace's row does, with its
    /// notice, and has this Mac's host word how it went for the agent of the pane `agentID`.
    ///
    /// A lost answer of the host to the report is asked for once more under the same id, which the host answers as the
    /// first.
    func addProject(
        _ add: WorkspaceToolApply.AddProject,
        _ arguments: [String: JSONValue],
        agentID: String
    ) async -> MCPToolResult {
        // Re-check after await: an agent that is gone is answered by no one.
        guard let app, let info = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        let outcome = await Self.added(add, in: info.project)
        await app.groupRecords.flush()
        return await app.reportApplied(
            WorkspaceToolApplied(id: add.id, outcome: outcome),
            of: DrakkarMCPTools.addWorkspaceProject,
            arguments: arguments,
            agentID: agentID,
            check: DrakkarMCPTools.listWorkspaces
        )
    }

    /// Adds the project `add` names to the workspace of `project` it names, and tells how it went.
    private static func added(_ add: WorkspaceToolApply.AddProject, in project: ProjectStore) async
        -> WorkspaceToolApplied.Outcome
    {
        guard let workspace = project.workspaces.first(where: { PathKey.normalized($0.path) == add.workspace }),
            let group = project.workspaceGroup(of: workspace)
        else { return .projectAdded(nil) }
        let key = PathKey.normalized(add.project)
        let root = project.repository.projects.first { PathKey.normalized($0.path) == key }?.path ?? add.project
        switch await project.addProject(root, to: workspace) {
        case .failure(let failure):
            return .addFailed(failure.message)
        case .success:
            let member = project.workspaceGroup(of: workspace)?.member(of: root)
            let worktree = member?.worktree ?? WorkspaceGroup.memberFolder(of: root, root: group.root, in: group.folder)
            return .projectAdded(
                WorkspaceToolApplied.AddedProject(
                    worktree: worktree,
                    base: member?.base,
                    setup: project.services.workspaceRuns.lastRuns(in: PathKey.normalized(worktree))?.setup
                )
            )
        }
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
