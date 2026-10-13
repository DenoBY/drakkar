import DrakkarCore
import DrakkarServices
import Foundation

/// Git facts of a working copy that Review shows and its dialogs need.
package nonisolated struct CopyFacts: Sendable {
    package var status: StatusSnapshot
    /// Commits of the copy's branch that the main branch does not have, newest first; empty for main.
    package var commits: [Commit]

    /// Branch checked out in the copy.
    package var branch: String? { status.branch }
    /// Uncommitted paths, untracked ones included.
    package var uncommitted: [String] { status.changes.map(\.path) }
}

extension ReviewStore {
    /// Reads the status of a copy and, for a workspace, its commits not in `base`.
    func copyFacts(of workspace: WorkspaceModel, base: String) async throws -> CopyFacts {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let status = try await git.status(in: workspace.path)
        guard !workspace.isMain, let branch = status.branch ?? workspace.branch else {
            return CopyFacts(status: status, commits: [])
        }
        let commits = try await git.log(LogQuery(scope: .revisions(["\(base)..\(branch)"])), in: project.project.root)
        return CopyFacts(status: status, commits: commits)
    }

    /// True while `workspace` is still a copy of the project.
    func isCurrent(_ workspace: WorkspaceModel) -> Bool {
        guard let project else { return false }
        return workspace.isMain || project.workspaces.contains { $0 === workspace }
    }

    /// Looks up the pull request of a pushed workspace branch.
    func loadPullRequest(of workspace: WorkspaceModel, facts: CopyFacts) {
        guard !workspace.isMain, let upstream = facts.status.upstream, let github = services?.github else { return }
        let branch = ReviewNaming.remoteBranch(fromUpstream: upstream)
        let key = Self.key(workspace)
        Task { [weak self] in
            do {
                guard let found = try await github.pullRequest(forBranch: branch, in: workspace.path) else { return }
                self?.pullRequests[key] = ReviewPullRequest(found)
            } catch {
                // No gh, signed out or offline: the header simply has no PR chip.
                Self.log.debug("No pull request info: \(String(describing: error), privacy: .private)")
            }
        }
    }

    // MARK: - Merge

    /// Opens the Merge dialog for a workspace.
    package func beginMerge(_ workspace: WorkspaceModel) async {
        guard !workspace.isMain, let project else { return }
        do {
            let base = mainBranch
            let facts = try await copyFacts(of: workspace, base: base)
            let stats = try await project.services.git.numstat(
                .sinceMergeBase(base: base),
                paths: [],
                in: workspace.path
            )
            guard let branch = facts.branch ?? workspace.branch else {
                notice = .failure(title: "Nothing to merge", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            show(
                .merge(
                    MergeFacts(
                        workspace: workspace,
                        branch: branch,
                        target: base,
                        commits: facts.commits,
                        fileCount: stats.count,
                        additions: stats.reduce(0) { $0 + ($1.additions ?? 0) },
                        deletions: stats.reduce(0) { $0 + ($1.deletions ?? 0) },
                        uncommittedInTarget: project.uncommittedCount,
                        unsentNotes: notes(of: workspace).count,
                        uncommittedInWorkspace: facts.uncommitted,
                        tip: facts.status.head
                    )
                )
            )
        } catch {
            notice = .failure(title: "Merge not started", detail: ProjectStore.message(of: error))
        }
    }

    /// Merges the workspace of the open Merge dialog into the main branch.
    ///
    /// Git checks for conflicts first; on a conflict nothing changes and the conflict dialog opens.
    /// The workspace is deleted afterwards only when nothing changed in it since the dialog opened.
    ///
    /// - Parameters:
    ///   - way: Merge commit, squash or rebase.
    ///   - deleteAfter: Deletes the workspace, its branch and its tab after a clean merge.
    package func runMerge(_ way: MergeWay, deleteAfter: Bool) async {
        guard case .merge(let facts) = dialog, let project, !isRunning else { return }
        let generation = dialogGeneration
        let workspace = facts.workspace
        // The main checkout may have switched branches, or the workspace gone, since the dialog opened.
        guard mainBranch == facts.target, isCurrent(workspace) else {
            closeDialog()
            notice = .failure(
                title: "Nothing merged",
                detail: "\(facts.target) or \(workspace.name) changed since the dialog opened. Open it again."
            )
            return
        }
        isRunning = true
        defer { isRunning = false }
        let outcome: MergeOutcome
        do {
            outcome = try await project.services.git.merge(
                facts.branch,
                strategy: strategy(way, facts: facts),
                in: project.project.root
            )
        } catch {
            closeDialog(ifStill: generation)
            notice = .failure(title: "Merge failed", detail: ProjectStore.message(of: error))
            await project.refreshGit()
            return
        }
        switch outcome {
        case .conflicted(let paths, let withUncommitted):
            let files = await conflictFiles(paths, branch: facts.branch, counted: !withUncommitted)
            // Re-check after await: the merge dialog may have been closed meanwhile.
            guard dialogGeneration == generation else { return }
            show(
                .conflict(
                    ConflictFacts(
                        workspace: workspace,
                        branch: facts.branch,
                        target: facts.target,
                        files: files,
                        withUncommittedChanges: withUncommitted
                    )
                )
            )
        case .merged(_, let uncommitted):
            closeDialog(ifStill: generation)
            await markMerged(workspace)
            let deleted = deleteAfter ? await deleteAfterMerge(way, facts: facts) : false
            var stash: String?
            if case .keptInStash(let commit) = uncommitted { stash = commit }
            if !deleteAfter || deleted {
                notice = .merged(
                    name: workspace.name,
                    commits: facts.commits.count,
                    files: facts.fileCount,
                    workspaceDeleted: deleted,
                    stash: stash
                )
            }
            await project.refreshGit()
            if target != nil { reload() }
        }
    }

    private func strategy(_ way: MergeWay, facts: MergeFacts) -> MergeStrategy {
        switch way {
        case .mergeCommit:
            return .mergeCommit(message: nil)
        case .squash:
            let title = project?.tab(for: facts.workspace)?.agentPane?.sessionTitle
            return .squash(
                message: ReviewNaming.squashMessage(title: title, commits: facts.commits, branch: facts.branch)
            )
        case .rebase:
            return .rebase(branchWorktree: facts.workspace.path)
        }
    }

    /// Deletes a merged workspace unless it changed during the merge; true when it is gone.
    ///
    /// After a merge commit or a rebase the branch is in main, so it goes with `branch -d`. A squash
    /// leaves the branch unmerged in git's eyes: it goes with `branch -D`, and only at the tip that
    /// was squashed.
    private func deleteAfterMerge(_ way: MergeWay, facts: MergeFacts) async -> Bool {
        let workspace = facts.workspace
        let changed: String?
        do {
            let now = try await copyFacts(of: workspace, base: facts.target)
            changed = Self.changeSince(
                tip: way == .squash ? facts.tip : nil,
                uncommitted: facts.uncommittedInWorkspace,
                now: now,
                // After a merge commit or a rebase every commit of the branch is in main; a squash copies
                // them into one new commit, so the branch's own commits stay outside main.
                unmerged: way == .squash ? facts.commits.count : 0
            )
        } catch {
            changed = ProjectStore.message(of: error)
        }
        if let changed {
            notice = .failure(title: "Merged; \(workspace.name) kept", detail: changed)
            return false
        }
        return await remove(workspace, branch: way == .squash ? .force : .ifMerged)
    }

    /// What changed in a workspace since a dialog read it, `nil` when nothing did.
    ///
    /// - Parameters:
    ///   - tip: The branch tip the dialog saw, `nil` to skip the check.
    ///   - uncommitted: Uncommitted paths the dialog showed.
    ///   - now: The workspace read again.
    ///   - unmerged: Commits allowed to be missing from main.
    /// - Returns: One sentence on what changed, `nil` when nothing did.
    static func changeSince(tip: String?, uncommitted: [String], now: CopyFacts, unmerged: Int) -> String? {
        let added = Set(now.uncommitted).subtracting(uncommitted)
        if !added.isEmpty {
            return "New uncommitted files: " + added.sorted().joined(separator: ", ")
        }
        if let tip, now.status.head != tip {
            return "The branch got new commits."
        }
        if now.commits.count > unmerged {
            return ReviewNaming.plural(now.commits.count, "commit is", "commits are") + " not in main."
        }
        return nil
    }

    /// Remembers the branch tip that went in, so the row says "merged" until the branch moves.
    private func markMerged(_ workspace: WorkspaceModel) async {
        guard let project else { return }
        do {
            let tip = try await project.services.git.status(in: workspace.path).head
            workspace.markMerged(tip: tip)
        } catch {
            Self.log.error("Reading the merged tip failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Conflicting files with the number of conflicts in each, read from git's trial merge.
    private func conflictFiles(_ paths: [String], branch: String, counted: Bool) async -> [ConflictFile] {
        guard counted, let project else { return paths.map { ConflictFile(path: $0, conflicts: nil) } }
        let git = project.services.git
        do {
            let check = try await git.checkMerge(branch, into: "HEAD", in: project.project.root)
            guard let tree = check.tree else { return paths.map { ConflictFile(path: $0, conflicts: nil) } }
            var files: [ConflictFile] = []
            for path in paths {
                let data = try await git.fileContents(path, at: .ref(tree), in: project.project.root)
                let count = data.flatMap { String(data: $0, encoding: .utf8) }.map(ReviewNaming.conflictCount(in:))
                files.append(ConflictFile(path: path, conflicts: count.flatMap { $0 > 0 ? $0 : nil }))
            }
            return files
        } catch {
            Self.log.error("Counting conflicts failed: \(String(describing: error), privacy: .private)")
            return paths.map { ConflictFile(path: $0, conflicts: nil) }
        }
    }

    /// Asks the workspace's claude to bring the main branch in and resolve the conflicts, then shows its tab.
    package func askAgentToResolve() {
        guard case .conflict(let facts) = dialog, let project else { return }
        let prompt = ReviewNaming.resolvePrompt(
            branch: facts.branch,
            target: facts.target,
            paths: facts.files.map(\.path)
        )
        guard let pane = runningAgent(of: facts.workspace), let tab = project.tab(for: facts.workspace) else {
            notice = .failure(
                title: "claude is not running",
                detail: "Start claude in \(facts.workspace.name), then ask again."
            )
            return
        }
        closeDialog()
        project.activate(tab)
        if center?.sendToAgent?(project, pane, prompt) != true {
            notice = .failure(title: "Not sent", detail: "The terminal of \(facts.workspace.name) is not ready yet.")
        }
    }

    // MARK: - Delete

    /// Opens the Delete workspace dialog.
    package func beginDelete(_ workspace: WorkspaceModel) async {
        guard !workspace.isMain, let project else { return }
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            let tab = project.tab(for: workspace)
            let folder = PathKey.normalized(workspace.path)
            let root = PathKey.normalized(project.project.root) + "/"
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            show(
                .delete(
                    DeleteFacts(
                        workspace: workspace,
                        branch: facts.branch ?? workspace.branch,
                        folder: folder.hasPrefix(root) ? String(folder.dropFirst(root.count)) : folder,
                        unsentNotes: notes(of: workspace).count,
                        uncommitted: facts.uncommitted,
                        unmergedCommits: facts.commits.count,
                        target: mainBranch,
                        agent: tab.map(\.primaryKind),
                        agentBusy: tab?.isBusy ?? false,
                        isMerged: workspace.isMerged,
                        tip: facts.status.head
                    )
                )
            )
        } catch {
            notice = .failure(title: "Workspace not deleted", detail: ProjectStore.message(of: error))
        }
    }

    /// Deletes the workspace of the open Delete dialog: its tab, folder and, unless kept, its branch.
    ///
    /// Nothing is deleted when the workspace changed since the dialog listed what would be lost.
    package func runDelete(keepBranch: Bool) async {
        guard case .delete(let facts) = dialog, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        closeDialog()
        let changed: String?
        do {
            let now = try await copyFacts(of: facts.workspace, base: facts.target)
            changed = Self.changeSince(
                tip: facts.tip,
                uncommitted: facts.uncommitted,
                now: now,
                unmerged: facts.unmergedCommits
            )
        } catch {
            changed = ProjectStore.message(of: error)
        }
        if let changed {
            notice = .failure(title: "\(facts.workspace.name) not deleted: it changed", detail: changed)
            return
        }
        _ = await remove(facts.workspace, branch: keepBranch ? .keep : .force)
    }

    /// Closes the workspace's tabs, then removes its folder; true when it is gone.
    func remove(_ workspace: WorkspaceModel, branch: BranchDeletion) async -> Bool {
        guard let project, isCurrent(workspace) else { return false }
        // The agent must not keep running in a folder that is about to disappear.
        for tab in project.tabs where tab.workspacePath == workspace.path {
            project.removeTab(tab)
        }
        notesByCopy[Self.key(workspace)] = nil
        pullRequests[Self.key(workspace)] = nil
        if target === workspace {
            review(project.main)
        }
        do {
            try await project.services.worktrees.remove(
                workspace.path,
                branch: branch,
                force: true,
                in: project.project.root
            )
        } catch {
            notice = .failure(title: "Workspace not deleted", detail: ProjectStore.message(of: error))
            await project.refreshGit()
            return false
        }
        await project.refreshGit()
        return true
    }

    // MARK: - Discard

    /// Opens the Discard dialog for the uncommitted changes of the main checkout.
    package func beginDiscard() async {
        guard let project else { return }
        let main = project.main
        do {
            let git = project.services.git
            let status = try await git.status(in: main.path)
            var found = try await git.diff(.workingTree, paths: [], contextLines: 0, in: main.path)
            let listed = Set(found.map(\.change.path))
            for change in status.changes where !listed.contains(change.path) && !NoisePaths.isNoise(change.path) {
                found.append(
                    change.kind == .untracked
                        ? await untrackedDiff(change.path, in: main.path).diff : FileDiff(change: change, hunks: [])
                )
            }
            let files = ReviewTree.ordered(found.map(ReviewFile.init))
            guard !files.isEmpty else {
                notice = .failure(title: "Nothing to discard", detail: "\(mainBranch) has no uncommitted changes.")
                return
            }
            show(
                .discard(DiscardFacts(files: files, head: status.head.map { String($0.prefix(7)) }, branch: mainBranch))
            )
        } catch {
            notice = .failure(title: "Discard not started", detail: ProjectStore.message(of: error))
        }
    }

    /// Throws away the uncommitted changes of `paths` in the main checkout.
    ///
    /// Cannot be undone.
    package func runDiscard(_ paths: [String]) async {
        guard case .discard = dialog, let project, !paths.isEmpty, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        closeDialog()
        do {
            try await project.services.git.discard(paths: paths, in: project.project.root)
        } catch {
            notice = .failure(title: "Discard failed", detail: ProjectStore.message(of: error))
        }
        await project.refreshGit()
        if target != nil { reload() }
    }

    // MARK: - Push and pull request

    /// The name the branch has, or gets, on origin: its upstream, else the session title, else the workspace name.
    func remoteBranch(of workspace: WorkspaceModel, upstream: String?) -> String {
        if let upstream { return ReviewNaming.remoteBranch(fromUpstream: upstream) }
        let title = project?.tab(for: workspace)?.agentPane?.sessionTitle
        return title.flatMap(ReviewNaming.branchSlug(from:)) ?? workspace.folderName
    }

    /// The name a workspace's branch has or would get on origin, for menu hints.
    package func plannedRemoteBranch(of workspace: WorkspaceModel) -> String {
        let upstream = target === workspace ? targetFacts?.status.upstream : nil
        return remoteBranch(of: workspace, upstream: upstream)
    }

    /// Why `name` cannot be the branch name on origin for the first push, `nil` when it can.
    ///
    /// The main branch's name and branches origin already has would push over someone else's work.
    func remoteNameProblem(_ name: String) async -> String? {
        guard let project else { return nil }
        if name == mainBranch { return "\(name) is the main branch." }
        let taken = await project.branchRefs().contains { $0.kind == .remote && $0.name == "origin/\(name)" }
        return taken ? "origin already has a branch \(name)." : nil
    }

    /// Pushes a workspace branch to origin under its readable name and sets the upstream.
    ///
    /// A first push under a name origin already uses opens Create pull request instead, where it can be changed.
    package func push(_ workspace: WorkspaceModel) async {
        guard !workspace.isMain, !isRunning else { return }
        isRunning = true
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                isRunning = false
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let remote = remoteBranch(of: workspace, upstream: facts.status.upstream)
            if facts.status.upstream == nil, let problem = await remoteNameProblem(remote) {
                isRunning = false
                notice = .failure(title: "Not pushed", detail: problem + " Pick another name for it.")
                await beginPullRequest(workspace)
                return
            }
            try await pushBranch(branch, as: remote, in: workspace)
            isRunning = false
            notice = .pushed(remoteBranch: remote, localBranch: branch, workspace: workspace.path)
            if target === workspace { reload() }
        } catch {
            isRunning = false
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
        }
    }

    private func pushBranch(_ branch: String, as remote: String, in workspace: WorkspaceModel) async throws {
        guard let project else { return }
        try await project.services.git.push(
            PushRequest(branch: branch, remoteBranch: remote, setUpstream: true),
            in: workspace.path
        )
    }

    private static func pushMessage(_ error: any Error) -> String {
        if case GitError.pushRejected = error {
            return "origin has commits this branch does not have. Bring them in first, then push again."
        }
        return ProjectStore.message(of: error)
    }

    /// The open (or draft) pull request of a workspace branch, `nil` when it has none.
    package func openPullRequest(of workspace: WorkspaceModel) -> ReviewPullRequest? {
        guard let found = pullRequests[Self.key(workspace)], found.state == .open || found.state == .draft else {
            return nil
        }
        return found
    }

    /// Opens the Create pull request dialog and checks whether `gh` is ready; nothing when a PR is open.
    package func beginPullRequest(_ workspace: WorkspaceModel) async {
        guard !workspace.isMain, let project, openPullRequest(of: workspace) == nil else { return }
        do {
            let base = mainBranch
            let facts = try await copyFacts(of: workspace, base: base)
            guard let branch = facts.branch else {
                notice = .failure(title: "No pull request", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let remote = remoteBranch(of: workspace, upstream: facts.status.upstream)
            let prefix = project.app?.settings.branchPrefix ?? WorktreeLayout().branchPrefix
            let refs = await project.branchRefs()
            let repository = await originName()
            let title =
                project.tab(for: workspace)?.agentPane?.sessionTitle
                ?? (facts.commits.count == 1 ? facts.commits[0].subject : workspace.name)
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            github = .checking
            show(
                .pullRequest(
                    PullRequestFacts(
                        workspace: workspace,
                        localBranch: branch,
                        remoteBranch: remote,
                        isPushed: facts.status.upstream != nil,
                        title: title,
                        body: ReviewNaming.pullRequestBody(commits: facts.commits),
                        bases: Self.bases(refs, prefix: prefix, main: base, excluding: remote),
                        defaultBase: base,
                        repository: repository
                    )
                )
            )
            await checkGitHub(in: workspace.path)
        } catch {
            notice = .failure(title: "No pull request", detail: ProjectStore.message(of: error))
        }
    }

    /// Branches a pull request can go into: local and origin branches, without workspace branches.
    static func bases(_ refs: [BranchRef], prefix: String, main: String, excluding remote: String) -> [BaseBranch] {
        let local = refs.filter { $0.kind == .local && !$0.name.hasPrefix(prefix) }
        let remotes = refs.filter { ref in
            guard ref.kind == .remote, !ref.name.hasSuffix("/HEAD") else { return false }
            let name = ReviewNaming.remoteBranch(fromUpstream: ref.name)
            return !name.hasPrefix(prefix) && name != remote
        }
        let mainFirst = local.filter { $0.name == main } + local.filter { $0.name != main }
        return mainFirst.map { BaseBranch(name: $0.name, isRemote: false, isDefault: $0.name == main) }
            + remotes.map { BaseBranch(name: $0.name, isRemote: true, isDefault: false) }
    }

    /// Checks `gh` again, after the user signed in.
    package func checkGitHub(in folder: URL) async {
        guard let github = services?.github else { return }
        self.github = .checking
        do {
            let availability = try await github.availability(in: folder)
            self.github =
                switch availability {
                case .notInstalled: .notInstalled
                case .signedOut: .signedOut
                case .ready: .ready
                }
        } catch is CancellationError {
            return
        } catch {
            Self.log.error("Checking gh failed: \(String(describing: error), privacy: .private)")
            self.github = .failed(Self.gitHubMessage(error))
        }
    }

    /// `github.com/owner/repo` of origin, `nil` without one.
    private func originName() async -> String? {
        guard let project else { return nil }
        do {
            let url = try await project.services.git.remoteURL(name: "origin", in: project.project.root)
            return url.map(ReviewNaming.displayName(ofRemoteURL:))
        } catch {
            Self.log.error("Reading origin's URL failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Pushes the branch if needed, then opens the pull request with `gh pr create`.
    ///
    /// - Parameters:
    ///   - remoteBranch: Name on origin; used only when the branch is not pushed yet.
    ///   - title: Title of the pull request.
    ///   - body: Description.
    ///   - base: Branch it goes into: local `main` or remote `origin/main`.
    ///   - isDraft: Opens it as a draft.
    package func createPullRequest(remoteBranch: String, title: String, body: String, base: String, isDraft: Bool)
        async
    {
        guard case .pullRequest(let facts) = dialog, github == .ready, !isRunning else { return }
        let generation = dialogGeneration
        let workspace = facts.workspace
        let name = remoteBranch.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            let head = facts.isPushed ? facts.remoteBranch : name
            let baseName = ReviewNaming.remoteBranch(fromUpstream: base)
            if !facts.isPushed {
                let problem =
                    head == baseName ? "\(head) is the base of the pull request." : await remoteNameProblem(head)
                if let problem {
                    notice = .failure(title: "Pick another name on origin", detail: problem)
                    return
                }
            }
            try await pushBranch(facts.localBranch, as: head, in: workspace)
            let draft = PullRequestDraft(base: baseName, head: head, title: title, body: body, isDraft: isDraft)
            guard let github = services?.github else { return }
            let created = try await github.createPullRequest(draft, in: workspace.path)
            pullRequests[Self.key(workspace)] = ReviewPullRequest(created)
            closeDialog(ifStill: generation)
            notice = .pullRequestOpened(
                number: created.number,
                url: created.url,
                remoteBranch: head,
                base: draft.base,
                isDraft: isDraft
            )
            if target === workspace { reload() }
        } catch {
            notice = .failure(title: "Pull request not created", detail: Self.gitHubMessage(error))
        }
    }

    private static func gitHubMessage(_ error: any Error) -> String {
        switch error {
        case GitHubError.notInstalled: "GitHub CLI is not installed: brew install gh"
        case GitHubError.signedOut: "GitHub CLI is not signed in: gh auth login"
        case GitHubError.commandFailed(_, let message): message
        case GitHubError.timedOut: "gh took too long to answer"
        case GitHubError.unexpectedOutput: "gh answered something unexpected"
        default: pushMessage(error)
        }
    }
}

extension ReviewPullRequest {
    init(_ pullRequest: PullRequest) {
        let state: State =
            switch pullRequest.state {
            case .open: pullRequest.isDraft ? .draft : .open
            case .closed: .closed
            case .merged: .merged
            }
        self.init(number: pullRequest.number, url: pullRequest.url, state: state)
    }
}
