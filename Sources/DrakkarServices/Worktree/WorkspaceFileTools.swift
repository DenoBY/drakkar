import DrakkarModel
import Foundation
import os

/// Looks at the files a project's workspaces get, for the Workspace settings sheet, the first-workspace
/// question and the agent's tool.
package protocol WorkspaceFileTools: Sendable {
    /// Returns those of `paths`, relative to the project, that git ignores there, one `check-ignore` for all.
    ///
    /// Only such a path may be synced. When git cannot tell what it ignores, none is.
    func ignoredPaths(_ paths: [String], in project: URL) async -> Set<String>

    /// Returns those of `paths`, relative to the project, that its main checkout has and git neither
    /// tracks nor ignores: a synced one is then not given to new workspaces, and an agent may commit it.
    ///
    /// A folder with any tracked file counts as tracked. When git cannot tell, none is.
    func visibleToGit(_ paths: [String], in project: URL) async -> Set<String>

    /// Returns the untracked files and folders of the main checkout each copied line brings into new
    /// workspaces that git does not ignore: an agent may commit them there.
    ///
    /// A line's paths are those it matches that the whole list copies too, so a `!` line keeps its
    /// paths out of the others', and a line without `/`, such as `.env`, finds `sub/.env` as well. A
    /// folder matched whole is one path ending with `/`; a folder git tracks files in gives its own
    /// untracked files. `!` lines have none.
    ///
    /// - Parameters:
    ///   - lines: The copied lines of the copy list, in gitignore syntax.
    ///   - project: Root of the main checkout.
    /// - Returns: The paths, sorted, of each line that has any, by the line as given; `nil` when git cannot tell.
    func visibleCopyPaths(_ lines: [String], in project: URL) async -> [String: [String]]?

    /// Returns those of `paths`, relative to the project, that git tracks there: such a path cannot be synced.
    ///
    /// A folder with any tracked file counts as tracked. `nil` when git cannot tell.
    func trackedPaths(_ paths: [String], in project: URL) async -> Set<String>?

    /// Adds `/<path>` to the repository's `info/exclude`, shared by all its worktrees, unless it is there;
    /// nothing is committed. The line names only that path, whatever characters its name has.
    ///
    /// - Parameters:
    ///   - path: A path relative to the root, such as `CLAUDE.local.md`.
    ///   - checkout: The main checkout or any worktree of the repository.
    /// - Throws: `GitError` when git has no folder for `checkout`, `WorkspaceFilesError` when the file
    ///   cannot be read or written.
    func ignoreOnThisMac(_ path: String, in checkout: URL) async throws

    /// Returns the usual heavy untracked folders and files (`vendor`, `node_modules`, `.env`, `.venv`)
    /// the project has, git ignores and `copy` does not name, with their sizes when counted in time.
    ///
    /// - Parameters:
    ///   - project: Root of the main checkout.
    ///   - copy: The project's copy list.
    /// - Returns: The entries in that order; none when git cannot tell.
    func notCopied(in project: URL, copy: [String]) async -> [NotCopiedEntry]

    /// Returns what the project's `.drakkar/workspace/` holds and whether git tracks any of it.
    func drakkarFolder(in project: URL) async -> DrakkarFolderFiles

}

/// ``WorkspaceFileTools`` with the project's git and its machine's files of workspace settings.
package struct LocalWorkspaceFileTools: WorkspaceFileTools {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let copier: WorkspaceCopier
    private let git: any GitClient
    /// The files of the projects' workspace settings on their machine: `info/exclude`, `.drakkar/workspace/` and what
    /// the main checkout holds that git sees or new workspaces miss.
    private let settings: any WorkspaceSettingsStore

    package init(git: any GitClient, settings: any WorkspaceSettingsStore) {
        copier = WorkspaceCopier(git: git)
        self.git = git
        self.settings = settings
    }

    package func ignoredPaths(_ paths: [String], in project: URL) async -> Set<String> {
        let paths = Set(paths.filter { !$0.isEmpty })
        guard !paths.isEmpty else { return [] }
        do {
            return try await copier.ignored(paths.sorted(), in: project)
        } catch {
            Self.log.error("Cannot tell which paths git ignores: \(String(describing: error), privacy: .private)")
            return []
        }
    }

    package func visibleToGit(_ paths: [String], in project: URL) async -> Set<String> {
        do {
            return try await settings.visibleToGit(paths, in: project)
        } catch {
            Self.log.error("Cannot ask what git sees: \(String(describing: error), privacy: .private)")
            return []
        }
    }

    @concurrent
    package func visibleCopyPaths(_ lines: [String], in project: URL) async -> [String: [String]]? {
        let lines = lines.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [:] }
        do {
            let copied = try await copier.matchingUntracked(lines, in: project)
            guard !copied.isEmpty else { return [:] }
            return try await copier.visibleUntracked(lines, among: copied, in: project)
        } catch {
            Self.log.error(
                "Cannot tell what git sees of the copy list: \(String(describing: error), privacy: .private)"
            )
            return nil
        }
    }

    package func trackedPaths(_ paths: [String], in project: URL) async -> Set<String>? {
        let paths = Set(paths.filter { !$0.isEmpty })
        guard !paths.isEmpty else { return [] }
        do {
            let tracked = try await trackedFiles(in: paths.sorted(), of: project)
            return paths.filter { path in tracked.contains { $0 == path || $0.hasPrefix(path + "/") } }
        } catch {
            Self.log.error("Cannot tell what git tracks: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    package func ignoreOnThisMac(_ path: String, in checkout: URL) async throws {
        let exclude = try await git.gitPath("info/exclude", in: checkout)
        try await settings.edit(.path(path), excludeFile: exclude)
    }

    package func notCopied(in project: URL, copy: [String]) async -> [NotCopiedEntry] {
        do {
            return try await settings.notCopied(in: project, copy: copy)
        } catch {
            Self.log.error("Cannot ask what new workspaces miss: \(String(describing: error), privacy: .private)")
            return []
        }
    }

    package func drakkarFolder(in project: URL) async -> DrakkarFolderFiles {
        let files: [String]
        do {
            files = try await settings.drakkarFolderFiles(in: project)
        } catch {
            Self.log.error("Cannot list .drakkar/workspace: \(String(describing: error), privacy: .private)")
            return DrakkarFolderFiles(isTracked: nil)
        }
        let prefix = DrakkarFolder.workspacePath + "/"
        let scripts = files.filter { $0 != WorkspaceConfig.relativePath }.map { String($0.dropFirst(prefix.count)) }
        var result = DrakkarFolderFiles(
            scripts: scripts,
            hasFiles: !files.isEmpty,
            hasConfig: files.contains(WorkspaceConfig.relativePath)
        )
        // An empty folder hides nothing from git, whatever its index says.
        guard result.hasFiles else { return result }
        do {
            let tracked = try await trackedFiles(in: [DrakkarFolder.workspacePath], of: project)
            result.isTracked = !tracked.isEmpty
            result.isConfigTracked = tracked.contains(WorkspaceConfig.relativePath)
        } catch {
            Self.log.error(
                "Cannot tell whether git tracks .drakkar/workspace: \(String(describing: error), privacy: .private)"
            )
            result.isTracked = nil
        }
        return result
    }

    /// The files at or under `paths` git tracks (in the index), by path from the root.
    private func trackedFiles(in paths: [String], of project: URL) async throws -> [String] {
        try await copier.trackedFiles(under: paths, in: project)
    }
}
