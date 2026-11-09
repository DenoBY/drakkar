import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ProjectStore {
    /// Pause after a burst of file changes before git is asked again.
    private static let refreshDelay = Duration.milliseconds(400)
    static let watchLatency = Duration.milliseconds(300)

    /// Checks whether the folder is a repository or holds repositories on its first level, then reads
    /// branches, worktrees and changes; the repositories it holds get a member store each.
    func refreshRepository() async {
        let root = project.root
        let added: [ProjectStore]
        do {
            let isGit = try await services.git.repositoryRoot(containing: root) != nil
            // A member's own nested repositories are not projects: only the first level of the root is.
            let nested = owner == nil ? await services.files.nestedRepositories(in: root) : []
            let hasCommits = isGit ? try await services.git.hasCommits(in: root) : nil
            // Re-check after await: a closed project makes no members.
            guard !isClosed else { return }
            repository = Self.repositoryState(of: project.root, hasCommits: hasCommits, nested: nested)
            added = adoptMembers(nested)
            if !isGit {
                repositoryRetryDelay = nil
                // Where the folder's workspaces and their subagents' copies go: no repository gives it.
                if !nested.isEmpty {
                    let settings = app?.settings ?? Settings()
                    worktreeLayout = try? await services.worktrees.groupLayout(
                        for: root,
                        isRepository: false,
                        settings: settings
                    )
                }
                await loadMembers(added)
                if added.isEmpty { await syncGroupModels() }
                await updateFolderWatches()
                return
            }
            // Agents put their own copies in a folder of the checkout; keep those out of git status.
            if let exclude = try? await services.git.gitPath("info/exclude", in: root) {
                for folder in services.agents.copyFolders {
                    try? await services.workspaceSettings.edit(.folder(folder), excludeFile: exclude)
                }
                // The repositories inside are projects of their own, not untracked folders of the root's;
                // their worktrees sit in the root's workspaces the same way.
                for folder in nested {
                    try? await services.workspaceSettings.edit(.folder(folder.lastPathComponent), excludeFile: exclude)
                }
            }
            // A project whose scripts sat in .drakkar/workspace/ before Drakkar kept them out of git, such as one set
            // up by an earlier version, gets the line now.
            await keepDrakkarFolderOutOfGit()
        } catch {
            // Not a plain folder: git failed (an unaccepted Xcode license, a timeout). A repository
            // stays one, an unchecked folder offers no git init, and git is asked again.
            Self.log.error("Repository check failed: \(String(describing: error), privacy: .private)")
            // Re-check after await: a project closed meanwhile asks git no more.
            guard !Task.isCancelled, app?.isOpen(self) == true else { return }
            scheduleRepositoryRetry()
            return
        }
        repositoryRetryDelay = nil
        await refreshGit()
        await loadMembers(added)
    }

    private func scheduleRepositoryRetry() {
        let delay = min((repositoryRetryDelay ?? Self.firstRepositoryRetry / 2) * 2, Self.longestRepositoryRetry)
        repositoryRetryDelay = delay
        repositoryRetry?.cancel()
        repositoryRetry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refreshRepository()
        }
    }

    private static let firstRepositoryRetry = Duration.seconds(5)
    private static let longestRepositoryRetry = Duration.seconds(300)

    /// Reads the branch, worktrees and line counts again; of overlapping calls, the worktree list of the
    /// one started last is shown.
    package func refreshGit() async {
        guard repository.isGit else {
            // A folder of several without git has its workspaces folder to watch all the same: the events of
            // its projects' worktrees there go to their stores.
            if repository.hasRepositories { await updateFolderWatches() }
            return
        }
        let generation = workspaceGeneration
        refreshesStarted += 1
        let number = refreshesStarted
        let inventory = await readInventory()
        do {
            try await refreshMainStatus(inventory: inventory)
            guard repository.rootHasCommits == true, let inventory else { return }
            // A list read before a workspace was created would drop it again, and its tab with it.
            // Creations still copying or setting up don't hold the list back: `adopt` leaves them out.
            // Overlapping refreshes may end in any order: one started earlier must not put its older
            // list over a newer one.
            if generation == workspaceGeneration, number > shownRefresh {
                shownRefresh = number
                adopt(inventory)
                await (owner ?? self).syncGroupModels(listed: self)
            }
            // Before the counts: they measure a workspace against where it merges.
            await readLocalBranches()
            await updateFolderWatches()
            await assignMissingPorts()
            let workRead = await refreshCounts()
            for copy in [main] + copies { copy.gitRevision += 1 }
            // A closed `⑂ N agent worktrees` row shows `N clean · Clean up` once each copy was checked:
            // copies never checked, on opening the project or new since, get it now; the others when
            // their row opens or Clean up asks, as the check walks the user's processes. The work the
            // counts just read is not read twice.
            let unchecked = agentWorktrees.values.contains {
                $0.contains { $0.availability == .present && $0.busyReasons == nil }
            }
            if unchecked { await refreshBusy(workRead: workRead) }
        } catch {
            Self.log.error("Git refresh failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Refreshes git after a fetch: the full pass when it moved a ref, else only the copies no folder
    /// watch follows; nothing when it was skipped.
    func refresh(after outcome: FetchOutcome) async {
        switch outcome {
        case .updated: await refreshGit()
        case .unchanged: await refreshUnwatchedCopies()
        case .skipped: break
        }
    }

    /// Reads the line counts and work of agents' copies and external worktrees again, which no folder
    /// watch follows, and starts the full pass when a folder of theirs is gone.
    ///
    /// No commit or ref moved, so their commit counts come from what was kept.
    func refreshUnwatchedCopies() async {
        guard repository.rootHasCommits == true else { return }
        let unwatched = (agentWorktrees.values.joined() + externalWorktrees).filter { $0.availability == .present }
        guard !unwatched.isEmpty else { return }
        await refreshCounts(of: unwatched)
        for copy in unwatched { copy.gitRevision += 1 }
        for copy in unwatched {
            // Re-check after await: a copy may have left the list meanwhile.
            guard copies.contains(where: { $0 === copy }), await services.files.isFolder(copy.path) == false else {
                continue
            }
            return scheduleRefresh()
        }
    }

    /// Reads again what `scope` covers: everything, or only the copies and the main checkout the
    /// changed paths touch.
    func refreshGit(_ scope: GitRefreshScope) async {
        guard case .paths(let paths) = scope, repository.rootHasCommits == true, let router = refreshRouter()
        else {
            await refreshGit()
            return
        }
        let targets = router.targets(of: paths)
        guard !targets.needsFullPass else {
            await refreshGit()
            return
        }
        if targets.main {
            let branch = main.branch
            do {
                try await refreshMainStatus(inventory: inventory)
            } catch {
                Self.log.error("Git refresh failed: \(String(describing: error), privacy: .private)")
            }
            main.gitRevision += 1
            // Every copy is measured against the main checkout's branch.
            if main.branch != branch {
                await refreshCounts()
                for copy in copies { copy.gitRevision += 1 }
                return
            }
            scheduleMergeChecks(after: [main])
            scheduleAgentFileChecks(after: [main])
        }
        let touched = copies.filter { targets.copies.contains(GitRefreshRouter.key(PathKey.normalized($0.path))) }
        await refreshCounts(of: touched)
        for copy in touched { copy.gitRevision += 1 }
    }

    /// Reads the main checkout's branch, upstream counts and changes.
    ///
    /// - Parameter inventory: The worktree list; worktrees nested in the main checkout are left out.
    /// - Throws: `GitError` when git cannot read the status or the counts.
    private func refreshMainStatus(inventory: Inventory?) async throws {
        let root = project.root
        let git = services.git
        // Worktrees nested in the main checkout show up as untracked folders; they are not its work.
        let status = try await git.status(in: root).excluding(nested: inventory.map { nested(in: $0, of: root) } ?? [])
        main.update(branch: status.branch)
        ahead = status.ahead
        behind = status.behind
        let upstream = status.upstreamState
        if upstream != self.upstream { self.upstream = upstream }
        uncommittedCount = status.changes.count
        trackedChangeCount = status.changes.filter { $0.kind != .untracked }.count
        if repository.rootHasCommits == false, status.head != nil { repository = repository.withRootCommit }
        let mainStats = try await git.numstat(.workingTree, paths: [], in: root)
        main.update(additions: mainStats.additionsTotal, deletions: mainStats.deletionsTotal)
        do {
            let operation = try await git.operationInProgress(in: root, status: status)
            if operation != inProgress { inProgress = operation }
        } catch {
            // The branch and counts are read; the stop shown keeps its last known state.
            Self.log.error("Reading a stopped merge or rebase failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// The router for the copies and folders as last read; `nil` before the first full refresh.
    private func refreshRouter() -> GitRefreshRouter? {
        guard let inventory, let commonDir, let layout = worktreeLayout else { return nil }
        let gitdirs = Dictionary(
            inventory.gitdirs.map { (PathKey.normalized($0.key), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        let present = copies.filter { $0.availability == .present }
        let workspacesFolders = [
            layout.workspacesFolder(project: project.root),
            project.root.appending(path: layout.legacyFolder, directoryHint: .isDirectory),
        ]
        return GitRefreshRouter(
            mainRoot: PathKey.normalized(project.root),
            mainGitdir: gitdirs[PathKey.normalized(project.root)].map(PathKey.normalized),
            commonDir: PathKey.normalized(commonDir),
            workspacesFolders: workspacesFolders.map(PathKey.normalized),
            mainBranch: main.branch,
            copies: present.map { copy in
                let key = PathKey.normalized(copy.path)
                return GitRefreshRouter.Copy(
                    folder: key,
                    gitdir: gitdirs[key].map(PathKey.normalized),
                    branch: copy.branch,
                    base: refreshBase(of: copy)
                )
            }
        )
    }

    /// The branch whose move reads `copy` again: a workspace's default base, an agent's copy's parent's
    /// branch; `nil` for external worktrees.
    private func refreshBase(of copy: WorkspaceModel) -> String? {
        if workspaces.contains(where: { $0 === copy }) { return defaultBase(of: copy) }
        return agentWorktrees.first { $0.value.contains { $0 === copy } }.map { countBase(of: $0.key) }
    }

    /// Keeps a Location inside the repository out of the main checkout's status, Files and Open file:
    /// the `worktree-create` hook may put subagents' copies there before any workspace is made.
    private func excludeFromStatus(_ folder: String) async {
        do {
            let exclude = try await services.git.gitPath("info/exclude", in: project.root)
            try await services.workspaceSettings.edit(.folder(folder), excludeFile: exclude)
            excludedLocationFolder = folder
        } catch WorkspaceFilesError.readFailed(let path, _) {
            // A file that is not text stays so: asking again on every refresh would only repeat this.
            Self.log.error("info/exclude is not readable: \(path, privacy: .private)")
            excludedLocationFolder = folder
        } catch {
            // Most likely written meanwhile by another refresh; the next one tries again.
            Self.log.error("Excluding the workspaces folder failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Reads where the workspaces live and what worktrees the repository has; `nil` when git fails.
    private func readInventory() async -> Inventory? {
        let root = project.root
        do {
            let layout = try await services.worktrees.layout(for: root, settings: app?.settings ?? Settings())
            worktreeLayout = layout
            if let folder = layout.rootFolder(inside: root), folder != excludedLocationFolder {
                await excludeFromStatus(folder)
            }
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

    /// Refreshes git soon; bursts of calls collapse into one refresh that covers all of them.
    ///
    /// - Parameter scope: What to read again; the whole pass unless FSEvents named the paths.
    func scheduleRefresh(_ scope: GitRefreshScope = .full) {
        pendingRefresh = pendingRefresh.map { $0.merged(with: scope) } ?? scope
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard let self, !Task.isCancelled else { return }
            // Requests up to here join this refresh; later ones wait for the next.
            let scope = self.pendingRefresh ?? .full
            self.pendingRefresh = nil
            await self.refreshGit(scope)
            self.refreshTask = nil
            if let next = self.pendingRefresh {
                self.pendingRefresh = nil
                self.scheduleRefresh(next)
            }
        }
    }

    /// Refreshes git for the events of a watched folder, when any of them can change what it shows.
    func scheduleRefresh(for events: [FileEvent]) {
        if let scope = watchFilter.refreshScope(for: events) { scheduleRefresh(scope) }
    }

    /// Returns whether `path` may be a file of workspace settings: a settings file, an agent's copy-list file, or
    /// what is in or above a `.drakkar/workspace/`, whose scripts approvals hold.
    private func holdsWorkspaceSettings(_ path: String) -> Bool {
        let folder = "/" + WorkspaceConfig.folderPath
        return path.contains(folder + "/") || path.hasSuffix(folder) || path.hasSuffix("/" + DrakkarFolder.name)
            || agents.copyListFiles.contains { path.hasSuffix("/" + $0) }
    }

    /// Follows the project folder on disk; a member takes the events of its folder from its owner's stream
    /// (``routeToMembers(_:)``) and counts no sessions, as no window shows it.
    func startWatching() async {
        guard !isWatching else { return }
        isWatching = true
        guard owner == nil else {
            await updateFolderWatches()
            return
        }
        let changes = services.folderWatcher.changes(under: project.root, latency: Self.watchLatency)
        watchTask = Task { [weak self] in
            for await events in changes {
                guard let self else { return }
                // A plain folder, and a folder of several that is no repository itself, have nothing more to read.
                guard let own = self.routeToMembers(events), self.repository.isGit || self.repository == .unknown
                else { continue }
                self.takeEvents(own)
            }
        }
        await updateFolderWatches()
    }

    /// Refreshes what a batch of events under the project folder can change; an empty batch stands for
    /// events that were dropped.
    func takeEvents(_ events: [FileEvent]) {
        if events.isEmpty || events.contains(where: { holdsWorkspaceSettings($0.path) }) {
            Task {
                await reloadWorkspaceSettings()
                promoteSharedDatabaseStrips()
            }
        }
        scheduleRefresh(for: events)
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
        async let defaultBranchRead: Void = refreshDefaultBranch()
        do {
            let refs = try await services.git.refs(in: project.root)
            pruneFavourites(keeping: refs)
            await defaultBranchRead
            return refs
        } catch {
            Self.log.error("Reading refs failed: \(String(describing: error), privacy: .private)")
            return []
        }
    }

    /// A short message for an error from a service.
    static func message(of error: any Error) -> String {
        switch error {
        case let gitError as GitError: message(of: gitError)
        case WorktreeError.git(let gitError): message(of: gitError)
        case let hostError as HostError: HostErrorText.sentence(hostError)
        default: String(describing: error)
        }
    }

    /// The exit status of a failed git command and the lines it printed on stderr, without blank lines
    /// at the ends; `nil` for another error and for a command that printed one line or none.
    static func longFailure(of error: any Error) -> (status: Int32, lines: [String])? {
        let gitError: GitError
        switch error {
        case let error as GitError: gitError = error
        case WorktreeError.git(let error): gitError = error
        default: return nil
        }
        guard case .commandFailed(_, let status, _, let output) = gitError else { return nil }
        var lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            String(line.reversed().drop(while: \.isWhitespace).reversed())
        }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.count > 1 ? (status, lines) : nil
    }

    private static func message(of error: GitError) -> String {
        switch error {
        case .commandFailed(let command, let status, let message, _):
            message.isEmpty ? "git \(command) failed with exit status \(status)." : message
        case .timedOut(let command): "git \(command) took too long and was stopped."
        case .detachedHead: "HEAD is detached: check out a branch first."
        case .pushRejected(.remote(let reason, let explanation)):
            // The remote's own words say why; git's summary only names the hook that declined.
            "The remote refused the push: \(explanation.isEmpty ? reason : explanation.joined(separator: " "))"
        case .pushRejected: "The remote has commits this branch doesn’t have; nothing was pushed."
        case .gitNotFound: "git is not installed"
        case .noCommits: "The repository has no commits yet"
        case .stagedChanges: "Changes were staged there meanwhile; nothing merged. Commit or unstage them first."
        case .mergeInProgress, .rebaseInProgress, .updateConflicted, .operationChanged, .unresolvedConflicts,
            .changedOnDisk, .checkedOutElsewhere, .rebaseNeedsCheckout, .holdsRepository, .trashFailed:
            operationMessage(of: error)
        }
    }

    /// The message of an error about a merge or rebase, stopped or undone.
    private static func operationMessage(of error: GitError) -> String {
        switch error {
        case .mergeInProgress:
            "A merge is in progress: commit all of its files together, or undo it with git merge --abort."
        case .rebaseInProgress:
            "A rebase is in progress: finish it with git rebase --continue or undo it with git rebase --abort."
        case .updateConflicted(let paths):
            "The update conflicts in \(listed(paths)); it was undone and nothing changed."
        case .operationChanged(let isMerge):
            "The \(isMerge ? "merge" : "rebase") changed since you looked; open it again."
        case .unresolvedConflicts(let paths):
            "Conflict markers are still in \(listed(paths)): resolve them before committing, or mark "
                + "\(paths.count == 1 ? "it" : "them") resolved with git add in a terminal."
        case .changedOnDisk(let path):
            "\(path) changed on disk since Merge… opened, so nothing was written. Open Merge… again."
        case .checkedOutElsewhere(let branch, let folder): "\(branch) is checked out in \(folder.lastPathComponent)"
        case .rebaseNeedsCheckout(let branch): MergeTarget.rebaseRefusal(into: branch)
        default: choiceMessage(of: error)
        }
    }

    /// The message of an error from a choice that resolves a conflict.
    private static func choiceMessage(of error: GitError) -> String {
        switch error {
        case .holdsRepository(let folder): "\(folder)/ holds a git repository: move it out first."
        case .trashFailed(let path, let message): "\(path) could not be moved to the Trash: \(message)"
        default: message(of: error)
        }
    }

    /// Up to three paths, then how many more.
    private static func listed(_ paths: [String]) -> String {
        let shown = paths.prefix(3).joined(separator: ", ")
        return paths.count > 3 ? "\(shown) and \(paths.count - 3) more" : shown
    }
}

extension Array where Element == DiffStat {
    /// Lines added in all files; binary files count as zero.
    var additionsTotal: Int { reduce(0) { $0 + ($1.additions ?? 0) } }
    /// Lines removed in all files; binary files count as zero.
    var deletionsTotal: Int { reduce(0) { $0 + ($1.deletions ?? 0) } }
}

/// Path comparison that ignores a trailing slash and symlinks such as `/var` → `/private/var`.
nonisolated enum PathKey {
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
