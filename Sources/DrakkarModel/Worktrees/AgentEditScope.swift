#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The folders an agent in a workspace may edit files in; the main checkout's agent has none and
/// edits anywhere.
///
/// A workspace's agent works on its task in its own folder: the main checkout and the other
/// workspaces are read-only to it. A workspace of a folder of several repositories is one task, so its
/// folder and every project's worktree are in the scope; so is the folder of the workspace's subagent
/// copies. Folders the agent's tools write on their own, such as temporary ones, stay writable, unless they
/// hold a ``readOnly`` folder.
package struct AgentEditScope: Sendable, Hashable {
    /// The workspace's name in the tools, such as `login-form`.
    package var name: String
    /// The workspace's own folders: its worktree or folder first, then its projects' worktrees.
    package var folders: [URL]
    /// Further folders the agent's helpers edit in, such as the workspace's subagent copies.
    package var extraFolders: [URL]
    /// The main checkouts and the other workspaces of the project, refused even inside a folder that
    /// is writable otherwise, such as a project kept in a temporary folder.
    package var readOnly: [URL]
    /// The projects of a folder of several repositories that the workspace left out, at their main checkouts:
    /// read-only too, and the refusal tells how to get one.
    package var projectsLeftOut: [URL]
    /// The root without git of a workspace of a folder of several repositories, whose files the
    /// workspace's folder links to: read-only too, and the refusal says where they are changed.
    package var sharedRoot: SharedRoot?

    package init(
        name: String,
        folders: [URL],
        extraFolders: [URL] = [],
        readOnly: [URL] = [],
        projectsLeftOut: [URL] = [],
        sharedRoot: SharedRoot? = nil
    ) {
        self.name = name
        self.folders = folders
        self.extraFolders = extraFolders
        self.readOnly = readOnly
        self.projectsLeftOut = projectsLeftOut
        self.sharedRoot = sharedRoot
    }

    /// Returns true when the absolute `path` is `folder` itself or lies inside it.
    ///
    /// Both are compared as given, component by component: resolve links in both first.
    package static func contains(_ folder: String, _ path: String) -> Bool {
        let root = folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        guard root != "/" else { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    /// Returns the reason the agent reads when an edit of `path` is refused.
    ///
    /// - Parameters:
    ///   - path: The file as the tool named it.
    ///   - project: The project left out of the workspace that holds the file, `nil` for any other place.
    ///   - isRootFile: True when the file is one of ``sharedRoot``'s own, outside its projects.
    /// - Returns: The reason, addressed to the agent.
    package func refusal(of path: String, inProject project: URL? = nil, isRootFile: Bool = false) -> String {
        let own = folders.map(WorkspaceEnvironment.path(of:)).joined(separator: ", ")
        if let project {
            let other = project.standardizedFileURL.lastPathComponent
            return "Drakkar refused this edit: \(path) is in project \(other), which workspace \(name) does not "
                + "have; it is read-only from here. To change it, add \(other) to this workspace with the "
                + "add_workspace_project tool, then edit it in the workspace's own folder."
        }
        if isRootFile, let root = sharedRoot?.root {
            let folder = root.standardizedFileURL.lastPathComponent
            return "Drakkar refused this edit: \(path) is a file of the folder \(folder) itself, not of one of "
                + "its projects. Every workspace of \(folder) links to this one original, so it is read-only "
                + "from here: files of the folder are changed in the main folder, "
                + "\(WorkspaceEnvironment.path(of: root)), not in a workspace. In this workspace you edit only "
                + "files in \(own)."
        }
        return "Drakkar refused this edit: \(path) is outside workspace \(name). "
            + "In this workspace you edit only files in \(own); the main checkout and other workspaces are "
            + "read-only from here."
    }
}

/// A folder of several repositories without git, as an edit scope knows it: its own files, outside its
/// projects, are shared by every workspace through links.
package struct SharedRoot: Sendable, Hashable {
    package var root: URL
    /// The main checkouts of every project of the folder.
    package var projects: [URL]

    package init(root: URL, projects: [URL]) {
        self.root = root
        self.projects = projects
    }
}
