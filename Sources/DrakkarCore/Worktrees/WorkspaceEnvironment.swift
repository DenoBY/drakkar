import Foundation

/// Variables that setup, teardown and a workspace's panes get on top of the user's.
///
/// The name and the `ws-N` number keep ports and databases of workspaces apart; a linked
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
    /// Prefix of the names Drakkar gives workspaces.
    package static let namePrefix = "ws-"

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
