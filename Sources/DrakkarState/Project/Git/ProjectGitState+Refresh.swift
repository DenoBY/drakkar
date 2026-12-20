import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ProjectStore: ProjectWatchDelegate {
    var appSettings: Settings { app?.settings ?? Settings() }

    var isMember: Bool { owner != nil }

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
                watch.resetRepositoryRetry()
                // Where the folder's workspaces and their subagents' copies go: no repository gives it.
                if !nested.isEmpty {
                    let settings = app?.settings ?? Settings()
                    watch.worktreeLayout = try? await services.worktrees.groupLayout(
                        for: root,
                        isRepository: false,
                        settings: settings
                    )
                }
                await loadMembers(added)
                if added.isEmpty { await groups.syncGroupModels() }
                await watch.updateFolderWatches()
                return
            }
            // Agents put their own copies in a folder of the checkout; keep those out of git status.
            if let exclude = await settings.excludeFile() {
                // The repositories inside are projects of their own, not untracked folders of the root's;
                // their worktrees sit in the root's workspaces the same way.
                for folder in services.agents.copyFolders + nested.map(\.lastPathComponent) {
                    do {
                        try await services.workspaceSettings.edit(.folder(folder), excludeFile: exclude)
                    } catch {
                        // The folder then shows as untracked in Review, which loses nothing.
                        Self.log.error("Keeping a folder out of git failed", error: error, context: folder)
                    }
                }
            }
            // A project whose scripts sat in .drakkar/workspace/ before Drakkar kept them out of git, such as one set
            // up by an earlier version, gets the line now.
            await settings.keepDrakkarFolderOutOfGit()
        } catch {
            // Not a plain folder: git failed (an unaccepted Xcode license, a timeout). A repository
            // stays one, an unchecked folder offers no git init, and git is asked again.
            Self.log.error("Repository check failed", error: error)
            // Re-check after await: a project closed meanwhile asks git no more.
            guard !Task.isCancelled, app?.isOpen(self) == true else { return }
            watch.scheduleRepositoryRetry()
            return
        }
        watch.resetRepositoryRetry()
        await refreshGit()
        await loadMembers(added)
    }

    /// Reads the branch, worktrees and line counts again; of overlapping calls, the worktree list of the
    /// one started last is shown.
    package func refreshGit() async {
        guard repository.isGit else {
            // A folder of several without git has its workspaces folder to watch all the same: the events of
            // its projects' worktrees there go to their stores.
            if repository.hasRepositories { await watch.updateFolderWatches() }
            return
        }
        let started = watch.startRefresh()
        let inventory = await watch.readInventory()
        do {
            try await refreshMainStatus(inventory: inventory)
            guard repository.rootHasCommits == true, let inventory else { return }
            // Creations still copying or setting up don't hold the list back: `adopt` leaves them out.
            if watch.takesList(of: started) {
                worktrees.adopt(inventory)
                await (owner ?? self).groups.syncGroupModels(listed: self)
            }
            // Before the counts: they measure a workspace against where it merges.
            await readLocalBranches()
            await watch.updateFolderWatches()
            await worktrees.assignMissingPorts()
            let workRead = await worktrees.refreshCounts()
            for copy in [main] + copies { copy.gitRevision += 1 }
            gitState.refsRevision += 1
            // A closed `⑂ N agent worktrees` row shows `N clean · Clean up` once each copy was checked:
            // copies never checked, on opening the project or new since, get it now; the others when
            // their row opens or Clean up asks, as the check walks the user's processes. The work the
            // counts just read is not read twice.
            let unchecked = agentWorktrees.values.contains {
                $0.contains { $0.availability == .present && $0.busyReasons == nil }
            }
            if unchecked { await worktrees.refreshBusy(workRead: workRead) }
        } catch {
            Self.log.error("Git refresh failed", error: error)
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
        await worktrees.refreshCounts(of: unwatched)
        for copy in unwatched { copy.gitRevision += 1 }
        for copy in unwatched {
            // Re-check after await: a copy may have left the list meanwhile.
            guard copies.contains(where: { $0 === copy }), await services.files.isFolder(copy.path) == false else {
                continue
            }
            return watch.scheduleRefresh()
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
        // Last, once the counts are read: the log reads its labels again once.
        defer { if targets.refs { gitState.refsRevision += 1 } }
        if targets.main {
            let branch = main.branch
            do {
                try await refreshMainStatus(inventory: watch.inventory)
            } catch {
                Self.log.error("Git refresh failed", error: error)
            }
            main.gitRevision += 1
            // Every copy is measured against the main checkout's branch.
            if main.branch != branch {
                await worktrees.refreshCounts()
                for copy in copies { copy.gitRevision += 1 }
                return
            }
            scheduleMergeChecks(after: [main])
            agentCopies.scheduleAgentFileChecks(after: [main])
        }
        let touched = copies.filter { targets.copies.contains(GitRefreshRouter.key(PathKey.normalized($0.path))) }
        await worktrees.refreshCounts(of: touched)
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
        let nested = inventory.map { ProjectWatch.nested(in: $0, of: root) } ?? []
        let status = try await git.status(in: root).excluding(nested: nested)
        main.update(branch: status.branch)
        gitState.take(status)
        if repository.rootHasCommits == false, status.head != nil { repository = repository.withRootCommit }
        let mainStats = try await git.numstat(.workingTree, paths: [], in: root)
        main.update(additions: mainStats.additionsTotal, deletions: mainStats.deletionsTotal)
        do {
            let operation = try await git.operationInProgress(in: root, status: status)
            if operation != gitState.inProgress { gitState.inProgress = operation }
        } catch {
            // The branch and counts are read; the stop shown keeps its last known state.
            Self.log.error("Reading a stopped merge or rebase failed", error: error)
        }
    }

    /// The router for the copies and folders as last read; `nil` before the first full refresh.
    private func refreshRouter() -> GitRefreshRouter? {
        guard let inventory = watch.inventory, let commonDir = watch.commonDir, let layout = watch.worktreeLayout else {
            return nil
        }
        let gitdirs = Dictionary(
            inventory.gitdirs.map { (PathKey.normalized($0.key), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        let present = copies.filter { $0.availability == .present }
        let workspacesFolders = [
            layout.workspacesFolder(project: project.root),
            project.root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory),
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
        if workspaces.contains(where: { $0 === copy }) { return worktrees.defaultBase(of: copy) }
        return agentWorktrees.first { $0.value.contains { $0 === copy } }.map { worktrees.countBase(of: $0.key) }
    }

    /// Returns whether `path` may be a file of workspace settings: a settings file, an agent's copy-list file, or
    /// what is in or above a `.drakkar/workspace/`, whose scripts approvals hold.
    private func holdsWorkspaceSettings(_ path: String) -> Bool {
        let folder = "/" + WorkspaceConfig.folderPath
        return path.contains(folder + "/") || path.hasSuffix(folder) || path.hasSuffix("/" + DrakkarFolder.name)
            || agents.copyListFiles.contains { path.hasSuffix("/" + $0) } || isRootEnvFile(path)
    }

    /// True for a `.env` file of the project's root, which the machine reads with the workspace settings.
    private func isRootEnvFile(_ path: String) -> Bool {
        let file = URL(filePath: path)
        return SharedDatabaseWarning.isEnvFile(file.lastPathComponent)
            && PathKey.normalized(file.deletingLastPathComponent()) == PathKey.normalized(project.root)
    }

    func takeRootEvents(_ events: [FileEvent]) {
        // A plain folder, and a folder of several that is no repository itself, have nothing more to read.
        guard let own = groups.routeToMembers(events), repository.isGit || repository == .unknown else { return }
        takeEvents(own)
    }

    func routeToGroupMembers(_ events: [FileEvent]) -> [FileEvent]? {
        groups.routeToGroupMembers(events)
    }

    /// Refreshes what a batch of events under the project folder can change; an empty batch stands for
    /// events that were dropped.
    func takeEvents(_ events: [FileEvent]) {
        app?.sharedFiles.filesChanged(in: self, events)
        if events.isEmpty || events.contains(where: { holdsWorkspaceSettings($0.path) }) {
            Task {
                await settings.reload()
                setups.promoteSharedDatabaseStrips()
            }
        }
        watch.scheduleRefresh(for: events)
    }

    // MARK: - Actions

    /// Runs `git init` in a plain folder (no commit) and tells the user with a notice.
    package func initializeGit() async {
        guard repository == .plainFolder else { return }
        do {
            try await services.git.initRepository(at: project.root)
        } catch {
            notice = .failure(title: "git init failed", detail: ErrorText.of(error))
            return
        }
        repository = .git(hasCommits: false)
        await refreshGit()
        notice = .gitInitialized(branch: main.branch ?? "main")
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
}

extension Array where Element == DiffStat {
    /// Lines added in all files; binary files count as zero.
    var additionsTotal: Int { reduce(0) { $0 + ($1.additions ?? 0) } }
    /// Lines removed in all files; binary files count as zero.
    var deletionsTotal: Int { reduce(0) { $0 + ($1.deletions ?? 0) } }
}
