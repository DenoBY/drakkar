import Foundation

/// Variables that setup, teardown and a workspace's panes get on top of the user's.
///
/// The name keeps databases of workspaces apart and the block of ports their servers; a linked
/// workspace also names the other repositories' worktrees, so scripts can reach them.
package enum WorkspaceEnvironment {
    /// The workspace name, such as `ws-3`.
    package static let workspace = "DRAKKAR_WORKSPACE"
    /// The number of a `ws-N` workspace.
    package static let index = "DRAKKAR_WORKSPACE_INDEX"
    /// The name made safe for database and schema names, such as `ws_3`.
    package static let key = "DRAKKAR_WORKSPACE_KEY"
    /// Prefix of `DRAKKAR_LINKED_<PROJECT>`, the path of another member of a linked workspace.
    package static let linkedPrefix = "DRAKKAR_LINKED_"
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
    /// The variables Drakkar sets per workspace, but for `DRAKKAR_LINKED_*`.
    private static let names: Set<String> = [workspace, index, key, port, portBase, portCount, agentWorktrees, group]

    /// Returns whether Drakkar sets `name` per workspace; its own environment never holds one, so each
    /// workspace, the main checkout and other worktrees get only their own.
    package static func isWorkspaceVariable(_ name: String) -> Bool {
        names.contains(name) || name.hasPrefix(linkedPrefix)
    }

    /// Returns the variables of the workspace in `folder`, named after the folder.
    package static func variables(for folder: URL) -> [String: String] {
        variables(name: folder.lastPathComponent, linked: [])
    }

    /// Returns the variables of a workspace.
    ///
    /// - Parameters:
    ///   - name: Workspace name; for a linked workspace the link's, not the member folder's.
    ///   - linked: The other members of a linked workspace, empty otherwise.
    /// - Returns: `DRAKKAR_WORKSPACE`, `DRAKKAR_WORKSPACE_KEY`, `DRAKKAR_WORKSPACE_INDEX` for `ws-N`, and one
    ///   `DRAKKAR_LINKED_<PROJECT>` per member: the project folder name upper-cased, every character
    ///   but ASCII letters and digits turned into `_`, a repeated name suffixed `_2`, `_3`…
    package static func variables(name: String, linked: [WorkspaceLink.Member]) -> [String: String] {
        var variables = [workspace: name, key: databaseKey(name)]
        if name.hasPrefix(namePrefix), let number = Int(name.dropFirst(namePrefix.count)) {
            variables[index] = String(number)
        }
        for member in linked {
            let base = linkedPrefix + variableName(member.projectRoot.standardizedFileURL.lastPathComponent)
            var key = base
            var suffix = 2
            while variables[key] != nil {
                key = "\(base)_\(suffix)"
                suffix += 1
            }
            variables[key] = path(of: member.worktree)
        }
        return variables
    }

    /// Returns `PORT`, `DRAKKAR_PORT_BASE` and `DRAKKAR_PORT_COUNT` of a block; empty without one,
    /// as for the main checkout.
    package static func variables(ports: PortBlock?) -> [String: String] {
        guard let ports else { return [:] }
        return [port: String(ports.base), portBase: String(ports.base), portCount: String(ports.count)]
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
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
