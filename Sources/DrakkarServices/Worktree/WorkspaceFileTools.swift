import DrakkarModel
import Foundation
import os

/// A folder or file of the main checkout a new workspace does not get: git ignores it and the copy
/// list does not name it.
package struct NotCopiedEntry: Sendable, Hashable {
    /// The name as it is on disk, such as `Vendor`.
    package var name: String
    package var isFolder: Bool
    /// The size of its files, `nil` when they could not be counted in time.
    package var bytes: Int64?

    package init(name: String, isFolder: Bool, bytes: Int64?) {
        self.name = name
        self.isFolder = isFolder
        self.bytes = bytes
    }
}

/// An agent's copy to give the project's synced and copied files, from the workspace the copy was made from.
package struct AgentCopyFiles: Sendable, Hashable {
    /// The copy Drakkar's `worktree-create` hook made.
    package var copy: URL
    /// Root of the main checkout of the project whose agent asked for the copy.
    package var project: URL
    /// The project's copied lines, in gitignore syntax.
    package var patterns: [String]
    /// The paths the project syncs (``WorkspaceCopyList/syncedRoots``): linked to the parent's.
    package var synced: [String]
    /// The copied lines an agent saved that wait for the user's Allow while git sees their files
    /// (``ProjectWorkspaceSettings/markedCopyLines(_:)``): what the parent's git sees of them is not copied.
    package var marked: [String]
    /// True when the hook reused a copy it made before: it gets the links only.
    package var reused: Bool

    package init(
        copy: URL,
        project: URL,
        patterns: [String],
        synced: [String] = [],
        marked: [String] = [],
        reused: Bool = false
    ) {
        self.copy = copy
        self.project = project
        self.patterns = patterns
        self.synced = synced
        self.marked = marked
        self.reused = reused
    }
}

/// What copying the copy list into an agent's copy did.
package struct CopiedFiles: Sendable, Hashable {
    package var copied: CopyProgress
    package var failures: [FailedCopy]

    package init(copied: CopyProgress = CopyProgress(), failures: [FailedCopy] = []) {
        self.copied = copied
        self.failures = failures
    }
}

/// Looks at the files a project's workspaces get, for the Workspace settings sheet, the first-workspace
/// question and the agent's tool, and copies them into agents' copies.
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

    /// Links `request.synced` of the workspace an agent's copy was made from into it (``AgentFileLinks``),
    /// then, unless the copy is reused, copies the files `request.patterns` names from there, but those of
    /// `request.marked` that workspace's git sees, and that workspace's `.drakkar/workspace/` when the copy has none.
    ///
    /// A synced root not linked because git would see the link is cloned with the copied files instead:
    /// its edits then stay in the copy, but the agent has the files.
    ///
    /// - Returns: What was copied and what failed.
    /// - Throws: `WorktreeError.notAWorkspace` when the folder is not a copy Drakkar's hook made in this
    ///   project: a linked worktree whose marker says `subagent`, sharing git's data with the marker's
    ///   parent and the project. `WorktreeError.syncedFilesNotLinked` when the links could not be made:
    ///   nothing is copied then, so the hook's own links find the roots free.
    func copyIntoAgentCopy(_ request: AgentCopyFiles) async throws -> CopiedFiles
}

/// ``WorkspaceFileTools`` on the local disk, with git.
package struct LocalWorkspaceFileTools: WorkspaceFileTools {
    /// The names looked for at the project's root, matched without case.
    static let candidates = ["vendor", "node_modules", ".env", ".venv"]

    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let copier: WorkspaceCopier
    private let runner: any ProcessRunner
    private let git: any GitClient
    /// The files of the projects' workspace settings on their machine: `info/exclude` and `.drakkar/workspace/`.
    private let settings: any WorkspaceSettingsStore
    /// How long counting the sizes of ``notCopied(in:copy:)`` may take in all.
    private let sizeBudget: Duration

    package init(
        runner: any ProcessRunner,
        git: any GitClient,
        settings: any WorkspaceSettingsStore,
        sizeBudget: Duration = .seconds(2),
        agents: AgentRegistry = AgentAdapters.registry
    ) {
        copier = WorkspaceCopier(git: git, agents: agents)
        self.runner = runner
        self.git = git
        self.settings = settings
        self.sizeBudget = sizeBudget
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

    @concurrent
    package func visibleToGit(_ paths: [String], in project: URL) async -> Set<String> {
        let present = Set(paths.filter { !$0.isEmpty && Self.exists($0, in: project) })
        guard !present.isEmpty else { return [] }
        do {
            let ignored = try await copier.ignored(present.sorted(), in: project)
            let candidates = present.subtracting(ignored).sorted()
            guard !candidates.isEmpty else { return [] }
            let tracked = try await trackedFiles(in: candidates, of: project)
            return Set(candidates.filter { path in !tracked.contains { $0 == path || $0.hasPrefix(path + "/") } })
        } catch {
            Self.log.error("Cannot tell what git sees: \(String(describing: error), privacy: .private)")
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
        let names = (try? FileManager.default.contentsOfDirectory(atPath: project.path(percentEncoded: false))) ?? []
        let found = Self.candidates.flatMap { candidate in names.filter { $0.lowercased() == candidate } }
        guard !found.isEmpty else { return [] }
        let missing: [String]
        do {
            let ignored = try await copier.ignored(found, in: project)
            let covered = Set(copy.isEmpty ? [] : try await copier.matchingUntracked(copy, in: project))
            missing = found.filter { ignored.contains($0) && !covered.contains($0) && !covered.contains($0 + "/") }
        } catch {
            Self.log.error("Cannot tell what new workspaces miss: \(String(describing: error), privacy: .private)")
            return []
        }
        return await Self.measure(missing, in: project, budget: sizeBudget)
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

    package func copyIntoAgentCopy(_ request: AgentCopyFiles) async throws -> CopiedFiles {
        let parent = try await parent(of: request.copy, in: request.project)
        // The links first: the copy never writes through them, so `.claude/settings.local.json` stays the
        // parent's, as the rest of `.claude`.
        guard
            let visible = await AgentFileLinks.link(
                parent: parent,
                copy: request.copy,
                roots: request.synced,
                runner: runner
            )
        else { throw WorktreeError.syncedFilesNotLinked(request.copy) }
        guard !request.reused else { return CopiedFiles() }
        var patterns = WorkspaceConfig.withoutDrakkarFolder(request.patterns) + visible.map { "/" + $0 }
        // As a workspace gets the main checkout's: a `.drakkar/workspace/` the branch brings, tracked files and
        // all, stays the branch's.
        if !Self.exists(DrakkarFolder.workspacePath, in: request.copy),
            Self.exists(DrakkarFolder.workspacePath, in: parent)
        {
            patterns.append("/\(DrakkarFolder.workspacePath)/")
        }
        let linked = request.synced.map(WorkspaceCopyList.normalizedPath).filter { !visible.contains($0) }
        let result = await copier.copy(
            patterns,
            from: parent,
            to: request.copy,
            synced: linked,
            marked: request.marked,
            progress: nil
        )
        return CopiedFiles(copied: result.copied, failures: result.failures)
    }

    /// Returns the workspace a copy was made from, as the hook's marker names it, once the copy proves to
    /// be the hook's in this project.
    private func parent(of copy: URL, in project: URL) async throws -> URL {
        guard let gitdir = Self.linkedGitdir(of: copy),
            let marker = WorktreeMarkerStore.read(gitdir: gitdir), marker.createdBy == .subagent,
            let parentPath = marker.parent,
            Self.registers(copy, gitdir: gitdir)
        else { throw WorktreeError.notAWorkspace(copy) }
        let parent = URL(filePath: parentPath, directoryHint: .isDirectory)
        guard GitWorktreeInventory.canonical(parent) != GitWorktreeInventory.canonical(copy),
            let common = try? await git.commonDir(in: copy),
            let parentCommon = try? await git.commonDir(in: parent),
            let projectCommon = try? await git.commonDir(in: project),
            Set([common, parentCommon, projectCommon].map(GitWorktreeInventory.canonical)).count == 1
        else { throw WorktreeError.notAWorkspace(copy) }
        return parent
    }

    /// The gitdir a linked worktree's `.git` file names (`gitdir: <path>`); `nil` for anything else, such as the
    /// main checkout's `.git` folder.
    private static func linkedGitdir(of copy: URL) -> URL? {
        let file = copy.appending(path: ".git", directoryHint: .notDirectory).path(percentEncoded: false)
        var info = stat()
        guard lstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size < 4096,
            let text = FileManager.default.contents(atPath: file).flatMap({ String(data: $0, encoding: .utf8) }),
            let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir: ")
        else { return nil }
        let path = String(line.dropFirst("gitdir: ".count))
        let gitdir = path.hasPrefix("/") ? URL(filePath: path, directoryHint: .isDirectory) : copy.appending(path: path)
        return gitdir.standardizedFileURL
    }

    /// True when the gitdir names `copy` as its worktree: a `.git` file copied or written elsewhere
    /// points to a gitdir that does not name it back.
    private static func registers(_ copy: URL, gitdir: URL) -> Bool {
        let file = gitdir.appending(path: "gitdir", directoryHint: .notDirectory).path(percentEncoded: false)
        guard
            let named = FileManager.default.contents(atPath: file)
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimmingCharacters(in: .whitespacesAndNewlines),
            named.hasPrefix("/")
        else { return false }
        let worktree = URL(filePath: named, directoryHint: .notDirectory).deletingLastPathComponent()
        return GitWorktreeInventory.canonical(worktree) == GitWorktreeInventory.canonical(copy)
    }

    private static func exists(_ relative: String, in project: URL) -> Bool {
        var info = stat()
        return lstat(project.appending(path: relative).path(percentEncoded: false), &info) == 0
    }

    /// Counts the sizes of `names`; the ones not counted when `budget` runs out have none.
    @concurrent
    private static func measure(_ names: [String], in project: URL, budget: Duration) async -> [NotCopiedEntry] {
        let deadline = ContinuousClock.now + budget
        return names.map { name in
            let path = project.appending(path: name).path(percentEncoded: false)
            var info = stat()
            let isFolder = lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            return NotCopiedEntry(name: name, isFolder: isFolder, bytes: size(of: path, until: deadline))
        }
    }

    /// Adds up the sizes of the files at and under `path` without following links; `nil` past `deadline`.
    private static func size(of path: String, until deadline: ContinuousClock.Instant) -> Int64? {
        var total: Int64 = 0
        var pending = [path]
        while let next = pending.popLast() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
            var info = stat()
            guard lstat(next, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let names = (try? FileManager.default.contentsOfDirectory(atPath: next)) ?? []
                pending += names.map { next + "/" + $0 }
            case S_IFREG:
                total += Int64(info.st_size)
            default:
                break
            }
        }
        return total
    }
}
