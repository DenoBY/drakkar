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
            let base = member.map { " from \($0.base)" } ?? ""
            let who = workspace === info.workspace ? "You" : "Its agent"
            var lines = [
                "Added \(asked.project) to \(name) at \(WorkspaceEnvironment.path(of: path)), on branch "
                    + "\(group.branch)\(base). \(who) may edit it now."
            ]
            lines.append(Self.addedSetupLine(of: root, at: path, in: project))
            let after = project.workspaceGroup(of: workspace) ?? group
            if let neighbours = Self.neighboursLine(of: root, in: after, named: name, project: project) {
                lines.append(neighbours)
            }
            return MCPToolResult(text: lines.joined(separator: "\n"))
        }
    }

    /// How the setup of the project just added at `worktree` went, for the answer of `add_workspace_project`.
    private static func addedSetupLine(of root: RootProject, at worktree: URL, in project: ProjectStore) -> String {
        if let run = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(worktree))?.setup {
            let fix =
                run.succeeded
                ? "" : " \(WorkspaceSettingsMCPTools.workspaceSettings) with project \(root.name) shows its output."
            return "Its setup \(run.summary).\(fix)"
        }
        return "It has no setup."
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
        guard !others.isEmpty else { return nil }
        let names = WorkspaceTaskArguments.list(others.map(\.name))
        return "The setup of \(names) ran before \(root.name) was in \(name), and Drakkar does not run it again: if "
            + "one of them connects to \(root.name), run its setup again with "
            + "\(WorkspaceSettingsMCPTools.runWorkspaceSetup) and its name in project."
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
    static func mainProjectFacts(of project: ProjectStore) -> [JSONValue] {
        projectStores(of: project).map { root, store in
            var object: [String: JSONValue] = [
                "project": .string(root.name),
                "path": .string(WorkspaceEnvironment.path(of: root.path)),
            ]
            if let branch = store?.main.branch { object["branch"] = .string(branch) }
            return .object(object)
        }
    }

    /// What `list_workspaces` and `workspace_status` say of each project of the main checkout of a folder of
    /// several repositories: its name, branch and uncommitted files.
    static func mainProjectCounts(of project: ProjectStore) -> [JSONValue] {
        projectStores(of: project).map { root, store in
            var object: [String: JSONValue] = ["project": .string(root.name)]
            if let store {
                if let branch = store.main.branch { object["branch"] = .string(branch) }
                object["uncommitted_files"] = .number(Double(store.uncommittedCount))
            }
            return .object(object)
        }
    }

    /// Each project of a workspace of several repositories with its worktree's row as the project's store
    /// lists it.
    static func memberModels(of group: WorkspaceGroup, in project: ProjectStore) -> [GroupMemberModel] {
        let rootKey = PathKey.normalized(project.project.root)
        return group.members.map { member in
            let key = PathKey.normalized(member.project)
            let store = key == rootKey ? project : project.members.first { PathKey.normalized($0.project.root) == key }
            let worktree = PathKey.normalized(member.worktree)
            let model = store?.workspaces.first { PathKey.normalized($0.path) == worktree }
            return GroupMemberModel(
                name: member.project.standardizedFileURL.lastPathComponent,
                member: member,
                model: model
            )
        }
    }

    /// What `workspace_info` says of a workspace of several repositories: the projects its agent may change,
    /// each with its worktree, base and branch, and the others at their original folders, read-only.
    static func groupFacts(of group: WorkspaceGroup, in project: ProjectStore) -> [String: JSONValue] {
        let projects = memberModels(of: group, in: project).map { entry -> JSONValue in
            [
                "project": .string(entry.name),
                "path": .string(WorkspaceEnvironment.path(of: entry.member.worktree)),
                "base": .string(entry.member.base),
                "branch": .string(entry.model?.branch ?? group.branch),
            ]
        }
        let readOnly = project.projectsLeftOut(of: group).map { root -> JSONValue in
            [
                "project": .string(root.standardizedFileURL.lastPathComponent),
                "path": .string(WorkspaceEnvironment.path(of: root)),
            ]
        }
        return ["projects": .array(projects), "read_only": .array(readOnly)]
    }

    /// What `list_workspaces` and `workspace_status` say of each project of a workspace of several
    /// repositories: its name, branch, commits ahead and uncommitted files, as its store last read them.
    static func groupCounts(of group: WorkspaceGroup, in project: ProjectStore) -> [JSONValue] {
        memberModels(of: group, in: project).map { entry in
            let model = entry.model
            var object: [String: JSONValue] = [
                "project": .string(entry.name), "branch": .string(model?.branch ?? group.branch),
            ]
            if let ahead = model?.commitsAhead { object["commits_ahead"] = .number(Double(ahead)) }
            if let uncommitted = model?.uncommittedCount { object["uncommitted_files"] = .number(Double(uncommitted)) }
            return .object(object)
        }
    }

    /// The instructions' lines on a workspace of several repositories: its projects at their worktrees, the
    /// others at their original folders, and where its agent edits.
    static func groupLines(of group: WorkspaceGroup, in project: ProjectStore) -> [String] {
        let own = memberModels(of: group, in: project).map { entry in
            RootProject(name: entry.name, path: entry.member.worktree, isRoot: false)
        }
        let readOnly = project.projectsLeftOut(of: group).map { root in
            RootProject(name: root.standardizedFileURL.lastPathComponent, path: root, isRoot: false)
        }
        let folders = own.map { WorkspaceEnvironment.path(of: $0.path) }
        let others = ["the main checkout"] + (readOnly.isEmpty ? [] : ["the projects left out"]) + ["other workspaces"]
        return [
            projectsLine(own, readOnly: readOnly, inWorkspace: true),
            "Edit only files in \(folders.joined(separator: ", ")); \(WorkspaceTaskArguments.list(others)) are "
                + "read-only from here.",
        ]
    }

    /// The instructions' line on the projects of a folder of several repositories.
    ///
    /// - Parameters:
    ///   - projects: The projects the agent may change, each at its folder: in the main checkout all of them,
    ///     in a workspace those it holds.
    ///   - readOnly: The projects a workspace lacks, each at its original folder.
    ///   - inWorkspace: True in a workspace, false in the main checkout.
    /// - Returns: One line naming each project and its folder, the read-only ones apart.
    static func projectsLine(_ projects: [RootProject], readOnly: [RootProject], inWorkspace: Bool = false) -> String {
        func listed(_ projects: [RootProject]) -> String {
            WorkspaceTaskArguments.list(projects.map { "\($0.name) in \(WorkspaceEnvironment.path(of: $0.path))" })
        }
        guard inWorkspace else {
            return "This project is a folder of several git repositories, a project each: \(listed(projects))."
        }
        let holds = "This workspace holds projects \(listed(projects)), of a folder of several git repositories"
        guard !readOnly.isEmpty else { return holds + "." }
        return holds + "; the other projects are read-only here, and you read them in place: \(listed(readOnly))."
    }
}

/// A project of a workspace of several repositories: its worktree and the row its project's store lists for it.
struct GroupMemberModel {
    /// The project's folder name.
    let name: String
    let member: WorkspaceGroup.Member
    /// `nil` before the project's store read the worktree.
    let model: WorkspaceModel?
}
