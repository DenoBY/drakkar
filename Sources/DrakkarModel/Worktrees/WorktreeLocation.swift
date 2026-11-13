#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where Drakkar puts workspace folders outside the repository.
///
/// `<root>/<repo key>/<name>` for a workspace, `<root>/<root key>/<name>/<project>` for a project of a
/// workspace of a folder of several repositories (``WorkspaceGroup``), `<root>/<repo key>/agents/<workspace>/<name>`
/// for a subagent's copy.
package enum WorktreeLocation {
    /// The default of the Location setting.
    package static let defaultRoot = "~/.drakkar/worktrees"
    /// The folder under a repository's key that holds subagents' copies; no workspace may take its name.
    package static let agentsFolder = "agents"
    /// The workspace folder name under ``agentsFolder`` for copies made from the main checkout.
    package static let mainAgentsName = "main"
    /// The folder inside a repository older versions kept workspaces in.
    package static let oldDefaultFolder = ".worktrees"
    /// The prefix older versions gave a workspace's branch, as `worktree-ws-3` for `ws-3`.
    package static let legacyBranchPrefix = "worktree-"

    /// Returns the folder that holds the subagents' copies made from one workspace.
    ///
    /// - Parameters:
    ///   - root: The workspace root.
    ///   - key: The repository's key, `repoKey(name:commonDir:)`.
    ///   - workspace: The workspace name, ``mainAgentsName`` for the main checkout.
    /// - Returns: `<root>/<key>/agents/<workspace>`.
    package static func agentsPath(root: URL, key: String, workspace: String) -> URL {
        root.appending(path: key, directoryHint: .isDirectory)
            .appending(path: agentsFolder, directoryHint: .isDirectory)
            .appending(path: workspace, directoryHint: .isDirectory)
    }

    /// Returns the workspace root a Location setting names.
    ///
    /// - Parameters:
    ///   - setting: An absolute path or one starting with `~/`.
    ///   - home: The user's home folder.
    /// - Returns: `nil` for a relative path: workspaces then stay in that folder of the repository.
    package static func root(setting: String, home: URL) -> URL? {
        let path = setting.trimming(.whitespaces)
        if path == "~" {
            return home
        }
        if path.hasPrefix("~/") {
            return home.appending(path: String(path.dropFirst(2)), directoryHint: .isDirectory).standardizedFileURL
        }
        if path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
        }
        return nil
    }

    /// Returns the folder inside the repository that holds in-repository workspaces.
    ///
    /// - Parameter setting: The Location setting.
    /// - Returns: The setting itself when it is relative, else ``oldDefaultFolder``, where workspaces made by older
    ///   versions still live.
    package static func inRepositoryFolder(setting: String) -> String {
        let folder = setting.trimming(.whitespaces)
        guard !folder.hasPrefix("/"), folder != "~", !folder.hasPrefix("~/") else { return oldDefaultFolder }
        let trimmed = folder.trimming(ScalarSet(charactersIn: "/"))
        return trimmed.isEmpty ? oldDefaultFolder : trimmed
    }

    /// Returns the folder name that keeps one repository's workspaces apart from another's.
    ///
    /// Two clones named alike differ by the hash, and the same repository keeps its key wherever it is
    /// opened from, because every worktree shares one common dir.
    ///
    /// - Parameters:
    ///   - name: The repository folder name, shown first so the folder is easy to find.
    ///   - commonDir: The repository's `git rev-parse --git-common-dir`, with symlinks resolved.
    /// - Returns: The sanitized name, a dash and 8 hex digits of FNV-1a of the common dir path.
    package static func repoKey(name: String, commonDir: URL) -> String {
        var path = commonDir.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return sanitized(name) + "-" + FNV1a.hex32(path)
    }

    /// Returns the folder of a workspace.
    package static func workspacePath(root: URL, key: String, name: String) -> URL {
        root.appending(path: key, directoryHint: .isDirectory).appending(path: name, directoryHint: .isDirectory)
    }

    /// Keeps letters, digits, `.`, `_` and `-`; anything else becomes `-`, and a leading dot is dropped
    /// so the folder is not hidden.
    private static func sanitized(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let mapped = String(name.map { allowed.contains($0) ? $0 : "-" }).trimmingPrefix { $0 == "." }
        return mapped.isEmpty ? "repo" : String(mapped)
    }
}
