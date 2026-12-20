import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ProjectGitState {
    /// Reads the branch, worktrees and line counts again; of overlapping calls, the worktree list of the
    /// one started last is shown.
    package func refresh() async {
        guard model.repository.isGit else {
            // A folder of several without git has its workspaces folder to watch all the same: the events of
            // its projects' worktrees there go to their stores.
            if model.repository.hasRepositories { await watch.updateFolderWatches() }
            return
        }
        let started = watch.startRefresh()
        let inventory = await watch.readInventory()
        do {
            try await refreshMainStatus(inventory: inventory)
            guard model.repository.rootHasCommits == true, let inventory else { return }
            // Creations still copying or setting up don't hold the list back: `adopt` leaves them out.
            if watch.takesList(of: started) {
                worktrees.adopt(inventory)
                await (groups.owner ?? groups).syncGroupModels(listed: watch)
            }
            // Before the counts: they measure a workspace against where it merges.
            await readLocalBranches()
            await watch.updateFolderWatches()
            await worktrees.assignMissingPorts()
            let workRead = await worktrees.refreshCounts()
            for copy in [model.main] + model.copies { copy.gitRevision += 1 }
            refsRevision += 1
            // A closed `⑂ N agent worktrees` row shows `N clean · Clean up` once each copy was checked:
            // copies never checked, on opening the project or new since, get it now; the others when
            // their row opens or Clean up asks, as the check walks the user's processes. The work the
            // counts just read is not read twice.
            let unchecked = model.agentWorktrees.values.contains {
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
        case .updated: await refresh()
        case .unchanged: await refreshUnwatchedCopies()
        case .skipped: break
        }
    }

    /// Reads the line counts and work of agents' copies and external worktrees again, which no folder
    /// watch follows, and starts the full pass when a folder of theirs is gone.
    ///
    /// No commit or ref moved, so their commit counts come from what was kept.
    func refreshUnwatchedCopies() async {
        guard model.repository.rootHasCommits == true else { return }
        let unwatched = (model.agentWorktrees.values.joined() + model.externalWorktrees).filter {
            $0.availability == .present
        }
        guard !unwatched.isEmpty else { return }
        await worktrees.refreshCounts(of: unwatched)
        for copy in unwatched { copy.gitRevision += 1 }
        for copy in unwatched {
            // Re-check after await: a copy may have left the list meanwhile.
            guard model.copies.contains(where: { $0 === copy }), await services.files.isFolder(copy.path) == false
            else {
                continue
            }
            return watch.scheduleRefresh()
        }
    }

    /// Reads again what `scope` covers: everything, or only the copies and the main checkout the
    /// changed paths touch.
    func refresh(_ scope: GitRefreshScope) async {
        guard case .paths(let paths) = scope, model.repository.rootHasCommits == true, let router = refreshRouter()
        else {
            await refresh()
            return
        }
        let targets = router.targets(of: paths)
        guard !targets.needsFullPass else {
            await refresh()
            return
        }
        // Last, once the counts are read: the log reads its labels again once.
        defer { if targets.refs { refsRevision += 1 } }
        let main = model.main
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
                for copy in model.copies { copy.gitRevision += 1 }
                return
            }
            removals.scheduleMergeChecks(after: [main])
            agentCopies.scheduleAgentFileChecks(after: [main])
        }
        let touched = model.copies.filter { targets.copies.contains(GitRefreshRouter.key(PathKey.normalized($0.path))) }
        await worktrees.refreshCounts(of: touched)
        for copy in touched { copy.gitRevision += 1 }
    }

    /// Reads the main checkout's branch, upstream counts and changes.
    ///
    /// - Parameter inventory: The worktree list; worktrees nested in the main checkout are left out.
    /// - Throws: `GitError` when git cannot read the status or the counts.
    private func refreshMainStatus(inventory: Inventory?) async throws {
        let git = services.git
        let main = model.main
        // Worktrees nested in the main checkout show up as untracked folders; they are not its work.
        let nested = inventory.map { ProjectWatch.nested(in: $0, of: root) } ?? []
        let status = try await git.status(in: root).excluding(nested: nested)
        main.update(branch: status.branch)
        take(status)
        if model.repository.rootHasCommits == false, status.head != nil {
            model.repository = model.repository.withRootCommit
        }
        let mainStats = try await git.numstat(.workingTree, paths: [], in: root)
        main.update(additions: mainStats.additionsTotal, deletions: mainStats.deletionsTotal)
        do {
            let operation = try await git.operationInProgress(in: root, status: status)
            if operation != inProgress { inProgress = operation }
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
        let present = model.copies.filter { $0.availability == .present }
        let workspacesFolders = [
            layout.workspacesFolder(project: root),
            root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory),
        ]
        return GitRefreshRouter(
            mainRoot: PathKey.normalized(root),
            mainGitdir: gitdirs[PathKey.normalized(root)].map(PathKey.normalized),
            commonDir: PathKey.normalized(commonDir),
            workspacesFolders: workspacesFolders.map(PathKey.normalized),
            mainBranch: model.main.branch,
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
        if model.workspaces.contains(where: { $0 === copy }) { return worktrees.defaultBase(of: copy) }
        return model.agentWorktrees.first { $0.value.contains { $0 === copy } }.map { worktrees.countBase(of: $0.key) }
    }

    // MARK: - Actions

    /// Runs `git init` in a plain folder (no commit) and tells the user with a notice.
    package func initializeGit() async {
        guard model.repository == .plainFolder else { return }
        do {
            try await services.git.initRepository(at: root)
        } catch {
            delegate?.notice = .failure(title: "git init failed", detail: ErrorText.of(error))
            return
        }
        model.repository = .git(hasCommits: false)
        await refresh()
        delegate?.notice = .gitInitialized(branch: model.main.branch ?? "main")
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
