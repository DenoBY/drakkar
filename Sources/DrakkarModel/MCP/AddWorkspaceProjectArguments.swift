#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An `add_workspace_project` call: a project of a folder of several repositories to add to a workspace.
package struct AddWorkspaceProjectArguments: Sendable, Hashable {
    /// The project's name as the folder spells it.
    package var project: String
    /// The workspace's name in the tools; `nil` for the caller's own.
    package var workspace: String?

    package init(project: String, workspace: String? = nil) {
        self.project = project
        self.workspace = workspace
    }

    /// Reads an `add_workspace_project` call.
    ///
    /// - Parameters:
    ///   - arguments: The call's `arguments` as the agent sent them.
    ///   - rootProjects: The names of the folder's projects, the root first when it is one.
    /// - Returns: The project as the folder spells it, in any case, and the workspace; or what is wrong,
    ///   with the folder's projects when the project is missing or unknown.
    package static func parse(
        _ arguments: [String: JSONValue],
        rootProjects: [String]
    ) -> Result<AddWorkspaceProjectArguments, ParseError> {
        let known = WorkspaceTaskArguments.list(rootProjects)
        for key in ["project", "workspace"] {
            if let value = arguments[key], value.stringValue == nil, !value.isNull {
                return .failure(.init("`\(key)` must be a string."))
            }
        }
        guard let name = WorkspaceTaskArguments.text(arguments["project"]) else {
            return .failure(.init("`project` is required: the project to add, of \(known)."))
        }
        guard let project = WorkspaceTaskArguments.project(named: name, in: rootProjects) else {
            return .failure(.init("`project` names \(name), which is no project here; the projects are \(known)."))
        }
        return .success(
            AddWorkspaceProjectArguments(
                project: project,
                workspace: WorkspaceTaskArguments.text(arguments["workspace"])
            )
        )
    }
}

/// What `add_workspace_project` answers, the same on the Mac and on a server.
package enum AddedProjectWords {
    /// The refusal in the project `project` of one repository.
    package static func oneRepository(_ project: String) -> String {
        "\(DrakkarMCPTools.addWorkspaceProject) is only for a project of several repositories; \(project) is one "
            + "repository."
    }

    /// The refusal of the workspace `workspace` of one repository in the folder `project`.
    package static func notOfProjects(_ workspace: String, of project: String) -> String {
        "\(workspace) is not a workspace of \(project)'s projects."
    }

    /// The refusal of the project `project`, in the workspace `workspace` already at `worktree`.
    package static func alreadyIn(_ project: String, _ workspace: String, at worktree: URL) -> String {
        "\(project) is in \(workspace) already, at \(WorkspaceEnvironment.path(of: worktree))."
    }

    /// The answer when the project `project` was not added to `workspace`, for `reason`.
    package static func notAdded(_ project: String, to workspace: String, _ reason: String) -> String {
        "\(project) not added to \(workspace): \(reason)"
    }

    /// Why a project was not added to `workspace`, gone before the project was added.
    package static func wentAway(_ workspace: String) -> String {
        "\(workspace) went away."
    }

    /// The first line: where the project went and from what.
    ///
    /// - Parameters:
    ///   - project: The project's name.
    ///   - workspace: The workspace's name in the tools.
    ///   - worktree: The project's new worktree.
    ///   - branch: The workspace's branch.
    ///   - base: What the branch started from there, `nil` when not known.
    ///   - isCaller: True when the caller works in the workspace.
    /// - Returns: The line.
    package static func added(  // swiftlint:disable:this function_parameter_count
        _ project: String,
        to workspace: String,
        at worktree: URL,
        branch: String,
        base: String?,
        isCaller: Bool
    ) -> String {
        let from = base.map { " from \($0)" } ?? ""
        let who = isCaller ? "You" : "Its agent"
        return "Added \(project) to \(workspace) at \(WorkspaceEnvironment.path(of: worktree)), on branch "
            + "\(branch)\(from). \(who) may edit it now."
    }

    /// How the setup of the project just added went: its last run, `nil` when it has no setup.
    package static func setup(_ run: WorkspaceCommandRun?, project: String) -> String {
        guard let run else { return "It has no setup." }
        let tool = WorkspaceSettingsMCPTools.workspaceSettings
        let fix = run.succeeded ? "" : " \(tool) with project \(project) shows its output."
        return "Its setup \(run.summary).\(fix)"
    }

    /// The line naming the workspace's other projects with a setup, which ran before `project` was in it; `nil` when
    /// there are none.
    package static func neighbours(_ names: [String], of project: String, in workspace: String) -> String? {
        guard !names.isEmpty else { return nil }
        return "The setup of \(WorkspaceTaskArguments.list(names)) ran before \(project) was in \(workspace), and "
            + "Drakkar does not run it again: if one of them connects to \(project), run its setup again with "
            + "\(WorkspaceSettingsMCPTools.runWorkspaceSetup) and its name in project."
    }
}
