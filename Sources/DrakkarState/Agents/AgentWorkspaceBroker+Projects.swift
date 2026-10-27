import DrakkarCore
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

    /// The refusal of `action`, such as `create workspaces`, which needs a workspace of several repositories
    /// that Drakkar does not make yet.
    static func notYetInSeveral(_ action: String) -> MCPToolResult {
        .error("Drakkar cannot \(action) in a project of several repositories yet.")
    }

    /// `add_workspace_project`: one more project of the folder in a workspace of the caller's project.
    func addWorkspaceProject(_ arguments: [String: LSPAny], for info: AgentInfo) -> MCPToolResult {
        guard let names = Self.rootProjects(of: info.project) else {
            return .error(
                "\(DrakkarMCPTools.addWorkspaceProject) is only for a project of several repositories; "
                    + "\(info.project.project.name) is one repository."
            )
        }
        switch AddWorkspaceProjectArguments.parse(arguments, rootProjects: names) {
        case .failure(let error): return .error(error.message)
        case .success: return Self.notYetInSeveral("add projects to workspaces")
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

    /// What `workspace_info` says of each project of the main checkout of a folder of several repositories:
    /// its name, folder and branch.
    static func mainProjectFacts(of project: ProjectStore) -> [LSPAny] {
        projectStores(of: project).map { root, store in
            var object: [String: LSPAny] = [
                "project": .string(root.name),
                "path": .string(WorkspaceEnvironment.path(of: root.path)),
            ]
            if let branch = store?.main.branch { object["branch"] = .string(branch) }
            return .object(object)
        }
    }

    /// What `list_workspaces` and `workspace_status` say of each project of the main checkout of a folder of
    /// several repositories: its name, branch and uncommitted files.
    static func mainProjectCounts(of project: ProjectStore) -> [LSPAny] {
        projectStores(of: project).map { root, store in
            var object: [String: LSPAny] = ["project": .string(root.name)]
            if let store {
                if let branch = store.main.branch { object["branch"] = .string(branch) }
                object["uncommitted_files"] = .number(Double(store.uncommittedCount))
            }
            return .object(object)
        }
    }

    /// The instructions' line on the projects of a folder of several repositories.
    ///
    /// - Parameters:
    ///   - projects: The projects the agent may change, each at its folder: in the main checkout all of them,
    ///     in a workspace those it holds.
    ///   - readOnly: The projects a workspace lacks, each at its original folder.
    /// - Returns: One line naming each project and its folder, the read-only ones apart.
    static func projectsLine(_ projects: [RootProject], readOnly: [RootProject]) -> String {
        func listed(_ projects: [RootProject]) -> String {
            WorkspaceTaskArguments.list(projects.map { "\($0.name) in \(WorkspaceEnvironment.path(of: $0.path))" })
        }
        guard !readOnly.isEmpty else {
            return "This project is a folder of several git repositories, a project each: \(listed(projects))."
        }
        return "This workspace holds projects \(listed(projects)), of a folder of several git repositories; "
            + "the other projects are read-only here, and you read them in place: \(listed(readOnly))."
    }
}
