import DrakkarCore
import DrakkarServices
import Foundation

extension ProjectStore {
    /// Pause after a burst of file changes before git is asked again.
    private static let refreshDelay = Duration.milliseconds(400)
    static let watchLatency = Duration.milliseconds(300)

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
            // Agents put their worktrees in .claude/worktrees; keep those copies out of git status.
            if let exclude = try? await services.git.gitPath("info/exclude", in: root) {
                try? await WorkspaceFiles.excludeClaudeWorktrees(excludeFile: exclude)
            }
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
        let generation = workspaceGeneration
        let inventory = await readInventory()
        do {
            // Worktrees nested in the main checkout show up as untracked folders; they are not its work.
            let status = try await git.status(in: root).excluding(
                nested: inventory.map { nested(in: $0, of: root) } ?? []
            )
            main.update(branch: status.branch)
            ahead = status.ahead
            behind = status.behind
            uncommittedCount = status.changes.count
            trackedChangeCount = status.changes.filter { $0.kind != .untracked }.count
            if case .git(false) = repository, status.head != nil { repository = .git(hasCommits: true) }
            let mainStats = try await git.numstat(.workingTree, paths: [], in: root)
            main.update(additions: mainStats.additionsTotal, deletions: mainStats.deletionsTotal)
            guard case .git(true) = repository, let inventory else { return }
            // A list read before a workspace was created would drop it again, and its tab with it.
            if creatingWorkspace == nil, generation == workspaceGeneration {
                adopt(inventory)
            }
            updateFolderWatches()
            await app?.verifyLinks(touching: root)
            await refreshCounts()
        } catch {
            Self.log.error("Git refresh failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Reads where the workspaces live and what worktrees the repository has; `nil` when git fails.
    private func readInventory() async -> Inventory? {
        let root = project.root
        do {
            let layout = try await services.worktrees.layout(for: root, settings: app?.settings ?? Settings())
            worktreeLayout = layout
            if commonDir == nil {
                commonDir = try await services.git.commonDir(in: root)
            }
            return try await services.inventory.inventory(
                of: root,
                legacyFolder: layout.legacyFolder,
                drakkarRoot: layout.root
            )
        } catch {
            Self.log.error("Worktree list failed: \(String(describing: error), privacy: .private)")
            return nil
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

    private nonisolated static func isWorkspaceConfig(_ path: String) -> Bool {
        path.hasSuffix("/\(WorkspaceConfig.relativePath)") || path.hasSuffix("/.worktreeinclude")
    }

    func startWatching() {
        guard watchTask == nil else { return }
        let changes = services.fileWatcher.changes(under: project.root, latency: Self.watchLatency)
        watchTask = Task { [weak self] in
            for await events in changes {
                guard let self else { return }
                if self.repository == .plainFolder { continue }
                if events.isEmpty || events.contains(where: { Self.isWorkspaceConfig($0.path) }) {
                    self.workspaceConfigRevision += 1
                    self.promoteSharedDatabaseStrips()
                }
                if self.watchFilter.needsRefresh(events) { self.scheduleRefresh() }
            }
        }
        updateFolderWatches()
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
    /// The folders macOS links into `/private`.
    private static let privateLinks = ["/private/var/", "/private/tmp/", "/private/etc/"]

    static func normalized(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        // Foundation drops `/private` only from paths that exist; a missing workspace keeps git's
        // `/private/var/…` while its model, read when it existed, says `/var/…`.
        if privateLinks.contains(where: { path.hasPrefix($0) }) {
            path.removeFirst("/private".count)
        }
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }
}
