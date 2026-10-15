import DrakkarCore
import DrakkarServices
import Foundation

extension ProjectStore {
    /// Pause after a burst of file changes before git is asked again.
    private static let refreshDelay = Duration.milliseconds(400)
    private static let watchLatency = Duration.milliseconds(300)

    /// Checks whether the folder is a repository, then reads branches, worktrees and changes.
    func refreshRepository() async {
        let root = project.root
        do {
            if try await services.git.repositoryRoot(containing: root) == nil {
                repository = .plainFolder
                return
            }
            let hasCommits = try await services.git.hasCommits(in: root)
            repository = .git(hasCommits: hasCommits)
        } catch {
            Self.log.error("Repository check failed: \(String(describing: error), privacy: .private)")
            repository = .plainFolder
            return
        }
        await refreshGit()
    }

    /// Reads the branch, worktrees and line counts again; overlapping calls run once more at the end.
    package func refreshGit() async {
        guard repository.isGit else { return }
        let root = project.root
        let git = services.git
        do {
            let status = try await git.status(in: root)
            main.update(branch: status.branch)
            ahead = status.ahead
            behind = status.behind
            uncommittedCount = status.changes.count
            trackedChangeCount = status.changes.filter { $0.kind != .untracked }.count
            if case .git(false) = repository, status.head != nil { repository = .git(hasCommits: true) }
            let mainStats = try await git.numstat(.workingTree, paths: [], in: root)
            main.update(additions: mainStats.additionsTotal, deletions: mainStats.deletionsTotal)
            guard case .git(true) = repository else { return }
            let generation = workspaceGeneration
            let found = try await services.worktrees.workspaces(in: root)
            // A list read before a workspace was created would drop it again, and its tab with it.
            if creatingWorkspace == nil, generation == workspaceGeneration {
                adopt(found.filter(isWorkspaceFolder), listedByGit: true)
            }
            let base = main.branch ?? "HEAD"
            for workspace in workspaces {
                let stats: [DiffStat]
                do {
                    stats = try await git.numstat(.sinceMergeBase(base: base), paths: [], in: workspace.path)
                } catch {
                    // One broken worktree must not hide the counts of the others.
                    Self.log.error("Workspace counts failed: \(String(describing: error), privacy: .private)")
                    continue
                }
                // Re-check after await: the workspace may have been removed meanwhile.
                guard workspaces.contains(where: { $0 === workspace }) else { continue }
                workspace.update(additions: stats.additionsTotal, deletions: stats.deletionsTotal)
                await forgetMergeIfMoved(workspace)
            }
        } catch {
            Self.log.error("Git refresh failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// True for a worktree under the workspace root or the project's `.worktrees` folder.
    ///
    /// Other worktrees of the repository, and the checkout the project was opened from when that is
    /// itself a worktree, are not workspaces of this project.
    func isWorkspaceFolder(_ workspace: Workspace) -> Bool {
        let path = PathKey.normalized(workspace.path)
        return workspacesFolderKeys.contains { path.hasPrefix($0 + "/") }
    }

    /// The normalized paths of the folders the project's workspaces live in, from Settings: the
    /// in-repository folder and the workspace root, which only this repository's worktrees can be
    /// listed under.
    private var workspacesFolderKeys: [String] {
        let settings = app?.settings ?? Settings()
        let folder = project.root.appending(path: settings.inRepositoryWorktreesFolder, directoryHint: .isDirectory)
        let root = settings.worktreesRoot(home: FileManager.default.homeDirectoryForCurrentUser)
        return ([folder] + (root.map { [$0] } ?? [])).map(PathKey.normalized)
    }

    /// Updates the workspace list, keeping known models; new ones get their saved names.
    ///
    /// - Parameters:
    ///   - found: The workspaces to show.
    ///   - listedByGit: True when `found` is git's whole list; only then are saved names of folders
    ///     that are gone forgotten.
    func adopt(_ found: [Workspace], listedByGit: Bool) {
        var result: [WorkspaceModel] = []
        let paths = Set(found.map { PathKey.normalized($0.path) })
        for workspace in workspaces where paths.contains(PathKey.normalized(workspace.path)) {
            if let fresh = found.first(where: { PathKey.normalized($0.path) == PathKey.normalized(workspace.path) }) {
                workspace.update(branch: fresh.branch)
            }
            result.append(workspace)
        }
        let known = Set(result.map { PathKey.normalized($0.path) })
        let savedNames = app?.preferences(for: project.root).workspaceNames ?? [:]
        for workspace in found where !known.contains(PathKey.normalized(workspace.path)) {
            let model = WorkspaceModel(
                path: workspace.path,
                isMain: false,
                branch: workspace.branch,
                folderName: workspace.path.lastPathComponent
            )
            model.rename(savedNames[PathKey.normalized(workspace.path)])
            result.append(model)
        }
        if result.map(\.path) != workspaces.map(\.path) {
            // A workspace removed elsewhere loses its tabs too.
            let removed = workspaces.filter { old in !result.contains { $0 === old } }
            for workspace in removed {
                tabs(for: workspace).forEach(removeTab)
            }
            workspaces = result
            restartSessionCount()
        }
        // A name saved for a folder that is gone would pass to the next workspace made there. Names
        // under another workspaces folder (Settings changed) are kept for when it comes back.
        guard listedByGit else { return }
        let folders = workspacesFolderKeys.map { $0 + "/" }
        let gone = savedNames.keys.filter { key in
            folders.contains(where: key.hasPrefix) && !paths.contains(key)
        }
        guard !gone.isEmpty else { return }
        updatePreferences { entry in
            for key in gone { entry.workspaceNames[key] = nil }
        }
    }

    /// Refreshes git soon; bursts of calls collapse into one refresh.
    func scheduleRefresh() {
        if refreshTask != nil {
            refreshAgain = true
            return
        }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard let self, !Task.isCancelled else { return }
            await self.refreshGit()
            self.refreshTask = nil
            if self.refreshAgain {
                self.refreshAgain = false
                self.scheduleRefresh()
            }
        }
    }

    func startWatching() {
        guard watchTask == nil else { return }
        let changes = services.fileWatcher.changes(under: project.root, latency: Self.watchLatency)
        watchTask = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                if self.repository == .plainFolder { continue }
                self.scheduleRefresh()
            }
        }
        restartSessionCount()
    }

    /// Counts the interactive sessions of the root and every workspace, removed ones too, again after
    /// each change on disk; sdk sessions are hidden in the list by default, so they do not count.
    func restartSessionCount() {
        sessionsTask?.cancel()
        let updates = services.sessions.sessionUpdates(in: sessionScope)
        sessionsTask = Task { [weak self] in
            for await sessions in updates {
                guard let self else { return }
                let count = sessions.count { !$0.isSDK }
                if self.sessionCount != count { self.sessionCount = count }
            }
        }
    }

    // MARK: - Actions

    /// Runs `git init` in a plain folder (no commit) and tells the user with a notice.
    package func initializeGit() async {
        guard repository == .plainFolder else { return }
        do {
            try await services.git.initRepository(at: project.root)
        } catch {
            notice = .failure(title: "git init failed", detail: Self.message(of: error))
            return
        }
        repository = .git(hasCommits: false)
        await refreshGit()
        notice = .gitInitialized(branch: main.branch ?? "main")
    }

    /// Local and remote branches and tags, for the branch menu and the New workspace form.
    package func branchRefs() async -> [BranchRef] {
        guard repository.isGit else { return [] }
        do {
            return try await services.git.refs(in: project.root)
        } catch {
            Self.log.error("Reading refs failed: \(String(describing: error), privacy: .private)")
            return []
        }
    }

    /// A short message for an error from a service.
    static func message(of error: any Error) -> String {
        switch error {
        case GitError.commandFailed(_, _, let message): message
        case GitError.gitNotFound: "git is not installed"
        case GitError.noCommits: "The repository has no commits yet"
        case WorktreeError.git(let gitError): message(of: gitError)
        default: String(describing: error)
        }
    }
}

extension Array where Element == DiffStat {
    /// Lines added in all files; binary files count as zero.
    var additionsTotal: Int { reduce(0) { $0 + ($1.additions ?? 0) } }
    /// Lines removed in all files; binary files count as zero.
    var deletionsTotal: Int { reduce(0) { $0 + ($1.deletions ?? 0) } }
}

/// Path comparison that ignores a trailing slash and symlinks such as `/var` → `/private/var`.
enum PathKey {
    static func normalized(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }
}
