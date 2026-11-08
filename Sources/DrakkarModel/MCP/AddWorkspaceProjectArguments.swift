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
