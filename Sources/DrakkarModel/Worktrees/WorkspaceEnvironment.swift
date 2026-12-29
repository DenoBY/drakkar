#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Variables that setup, teardown and a workspace's panes get on top of the user's.
///
/// The name keeps databases of workspaces apart and the block of ports their servers.
package enum WorkspaceEnvironment {
    /// The workspace name, such as `ws-3`.
    package static let workspace = "DRAKKAR_WORKSPACE"
    /// The number of a `ws-N` workspace.
    package static let index = "DRAKKAR_WORKSPACE_INDEX"
    /// The name made safe for database and schema names, such as `ws_3`.
    package static let key = "DRAKKAR_WORKSPACE_KEY"
    /// The first port of the workspace's block, the one a single server listens on.
    package static let port = "PORT"
    /// The first port of the workspace's block, for scripts that need more than one.
    package static let portBase = "DRAKKAR_PORT_BASE"
    /// How many ports the block holds.
    package static let portCount = "DRAKKAR_PORT_COUNT"
    /// Prefix of the names Drakkar gives workspaces.
    package static let namePrefix = "ws-"
    /// The folder the `worktree-create` hook puts subagents' copies in, `WorktreeLocation.agentsPath`;
    /// every pane of a project under a workspace root gets it, the main checkout's too.
    package static let agentWorktrees = "DRAKKAR_AGENT_WORKTREES"
    /// The folder of a workspace of a folder of several repositories, where its agent runs: the
    /// `worktree-create` hook makes a copy of every project of it for a subagent started anywhere inside.
    package static let group = "DRAKKAR_WORKSPACE_GROUP"
    /// The folder of several repositories that ``group`` is a workspace of: git does not know it.
    package static let groupProject = "DRAKKAR_GROUP_PROJECT"
    /// The projects of a workspace of a folder of several repositories, one name per line, in the folder's order.
    package static let projects = "DRAKKAR_PROJECTS"
    /// The first port of the block of a workspace of a folder of several repositories, where each project's
    /// ten ports follow in the folder's order; a project's setup has its own ten in `PORT`.
    package static let groupPortBase = "DRAKKAR_GROUP_PORT_BASE"
    /// The variables Drakkar sets per workspace.
    private static let names: Set<String> = [
        workspace, index, key, port, portBase, portCount, agentWorktrees, group, groupProject, projects,
        groupPortBase,
    ]

    /// Returns whether Drakkar sets `name` per workspace; its own environment never holds one, so each
    /// workspace, the main checkout and other worktrees get only their own.
    package static func isWorkspaceVariable(_ name: String) -> Bool {
        names.contains(name)
    }

    /// Returns the variables of the workspace in `folder`, named after the folder.
    package static func variables(for folder: URL) -> [String: String] {
        variables(name: folder.lastPathComponent)
    }

    /// Returns the variables of a workspace.
    ///
    /// - Parameter name: Workspace name.
    /// - Returns: `DRAKKAR_WORKSPACE`, `DRAKKAR_WORKSPACE_KEY` and `DRAKKAR_WORKSPACE_INDEX` for `ws-N`.
    package static func variables(name: String) -> [String: String] {
        var variables = [workspace: name, key: databaseKey(name)]
        if let number = number(of: name) { variables[index] = String(number) }
        return variables
    }

    /// The highest `N` that counts toward the next `ws-N`: a typed name above it would overflow the count.
    package static let highestCountedNumber = 1_000_000_000

    /// Returns the `ws-N` above every number of `numbers` up to ``highestCountedNumber``.
    package static func name(above numbers: [Int]) -> String {
        let highest = numbers.filter { (0...highestCountedNumber).contains($0) }.max() ?? 0
        return "\(namePrefix)\(highest + 1)"
    }

    /// Returns `N` of a `ws-N` name, `nil` for any other name.
    package static func number(of name: String) -> Int? {
        guard name.hasPrefix(namePrefix) else { return nil }
        return Int(name.dropFirst(namePrefix.count))
    }

    /// Returns `PORT`, `DRAKKAR_PORT_BASE` and `DRAKKAR_PORT_COUNT` of a block; empty without one,
    /// as for the main checkout.
    package static func variables(ports: PortBlock?) -> [String: String] {
        guard let ports else { return [:] }
        return [port: String(ports.base), portBase: String(ports.base), portCount: String(ports.count)]
    }

    /// Returns `DRAKKAR_PROJECTS` of a workspace of several repositories: the projects' names in the
    /// folder's order; empty when no record names them.
    package static func variables(projects names: [String]?) -> [String: String] {
        guard let names else { return [:] }
        return [projects: names.joined(separator: "\n")]
    }

    /// Returns `DRAKKAR_GROUP_PORT_BASE` of the block of a workspace of several repositories; empty without one.
    package static func variables(groupPorts: PortBlock?) -> [String: String] {
        guard let groupPorts else { return [:] }
        return [groupPortBase: String(groupPorts.base)]
    }

    package struct Place {
        package var folder: URL
        package var ports: PortBlock?
        package var group: Group?

        package struct Group {
            package var root: URL
            package var projects: [String]?

            package init(root: URL, projects: [String]?) {
                self.root = root
                self.projects = projects
            }
        }

        package init(folder: URL, ports: PortBlock?, group: Group?) {
            self.folder = folder
            self.ports = ports
            self.group = group
        }
    }

    package static func variables(ofAgentIn workspace: Place?, layout: WorktreeLayout?) -> [String: String] {
        var variables: [String: String] = [:]
        if let workspace {
            variables = self.variables(for: workspace.folder)
            variables.merge(self.variables(ports: workspace.ports)) { _, port in port }
            if let group = workspace.group {
                variables[self.group] = path(of: workspace.folder)
                variables[groupProject] = path(of: group.root)
                variables.merge(self.variables(groupPorts: workspace.ports)) { _, port in port }
                variables.merge(self.variables(projects: group.projects)) { _, names in names }
            }
        }
        if let layout, let root = layout.root {
            let name = workspace?.folder.lastPathComponent ?? WorktreeLocation.mainAgentsName
            let copies = WorktreeLocation.agentsPath(root: root, key: layout.repoKey, workspace: name)
            variables[agentWorktrees] = path(of: copies)
        }
        return variables
    }

    /// `name` lower-cased with everything but ASCII letters and digits turned into `_`.
    static func databaseKey(_ name: String) -> String {
        variableName(name).lowercased()
    }

    /// `name` upper-cased with everything but ASCII letters and digits turned into `_`.
    static func variableName(_ name: String) -> String {
        String(
            name.uppercased().unicodeScalars.map { scalar in
                scalar.isASCII && (("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar))
                    ? Character(scalar) : "_"
            }
        )
    }

    /// The folder's path without a trailing `/`, as shells and scripts expect it.
    package static func path(of folder: URL) -> String {
        PathKey.standard(folder)
    }
}
