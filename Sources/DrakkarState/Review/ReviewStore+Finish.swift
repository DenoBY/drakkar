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

    /// True while `workspace` is still a copy of the project: the main checkout, a workspace, an agent's
    /// copy or an external worktree.
    func isCurrent(_ workspace: WorkspaceModel) -> Bool {
        guard let project else { return false }
        return workspace.isMain || project.copies.contains { $0 === workspace }
    }

    /// True when Review offers Merge for the copy: only Drakkar's workspaces merge into the main branch.
    ///
    /// An agent's copy goes back through its agent or a cherry-pick; an external worktree belongs to
    /// the tool that made it.
    package func canMerge(_ workspace: WorkspaceModel) -> Bool {
        workspace.isWorkspace
    }

    /// True when Review offers Push and Create pull request for the copy; the same copies as Merge.
    package func canPush(_ workspace: WorkspaceModel) -> Bool {
        workspace.isWorkspace
    }

    /// Looks up the pull request of a pushed branch: a workspace shows it in the header, and its target
    /// becomes the base of any copy's "vs".
    func loadPullRequest(of workspace: WorkspaceModel, facts: CopyFacts) {
        guard let upstream = facts.status.upstream, let github = services?.github else { return }
        let branch = ReviewNaming.remoteBranch(fromUpstream: upstream)
        let key = Self.key(workspace)
        Task { [weak self] in
            do {
                let found = try await github.pullRequest(forBranch: branch, in: workspace.path)
                guard let self else { return }
                if let found, !workspace.isMain { self.pullRequests[key] = ReviewPullRequest(found) }
                self.usePullRequestBase(found, of: workspace)
            } catch {
                // No gh, signed out or offline: no PR chip, and the base is found without it.
                Self.log.debug("No pull request info: \(String(describing: error), privacy: .private)")
            }
        }
    }

    // MARK: - Merge

    /// Opens the Merge dialog for a workspace.
    package func beginMerge(_ workspace: WorkspaceModel) async {
        guard canMerge(workspace), let project else { return }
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
        guard case .merge(let facts) = dialog, let project, !isRunning, canMerge(facts.workspace) else { return }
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
    /// was squashed. The branch follows Settings › Delete its branch when it is merged. Agents' copies
    /// inside the workspace that hold work or are busy keep it: that needs the Delete dialog.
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
        let removal: DeleteFacts
        do {
            removal = try await deleteFacts(of: workspace, mergedTip: way == .squash ? facts.tip : nil)
        } catch {
            notice = .failure(title: "Merged; \(workspace.name) kept", detail: Self.removalMessage(error))
            return false
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return false }
        // The agent may have written files since the check above: only what the Merge dialog listed is
        // agreed to be lost. Nested copies' folders it listed are not the workspace's own files here.
        let unseen = Set(removal.removed.uncommitted).subtracting(facts.uncommittedInWorkspace)
        if !unseen.isEmpty {
            notice = .failure(
                title: "Merged; \(workspace.name) kept",
                detail: "New uncommitted files: " + unseen.sorted().joined(separator: ", ")
            )
            return false
        }
        let choice = removal.confirmingOwnWork(removal.defaultChoice)
        guard case .success(.steps(let steps)) = removal.snapshot.plan(choice) else {
            notice = .failure(
                title: "Merged; \(workspace.name) kept",
                detail: "Agent worktrees in it hold work or are in use. Delete it from Review to see them."
            )
            return false
        }
        return await executeRemoval(steps, of: workspace, snapshot: removal.snapshot)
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
        guard let pane = runningAgent(of: facts.workspace), let tab = project.tab(of: pane) else {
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

    // MARK: - Push and pull request

    /// The branch type a `ws-N` branch is offered when Settings list it.
    private static let defaultBranchType = "feature"

    /// The name the branch has on origin: its upstream's, else its own; local and origin names are one.
    func remoteBranch(of workspace: WorkspaceModel, upstream: String?) -> String {
        if let upstream { return ReviewNaming.remoteBranch(fromUpstream: upstream) }
        return workspace.branch ?? workspace.folderName
    }

    /// The name a workspace's branch has or would get on origin, for menu hints.
    package func plannedRemoteBranch(of workspace: WorkspaceModel) -> String {
        let upstream = target === workspace ? targetFacts?.status.upstream : nil
        return remoteBranch(of: workspace, upstream: upstream)
    }

    /// True for a branch New workspace made without a name: `ws-N`.
    static func isUnnamed(_ branch: String) -> Bool {
        branch.hasPrefix("ws-") && Int(branch.dropFirst("ws-".count)) != nil
    }

    /// Returns the name offered for a `ws-N` branch before its first push: `type/slug` of the session
    /// title, or `type/ws-N` without one; `nil` when the branch has a name.
    package func proposedBranchName(for workspace: WorkspaceModel) -> BranchProposal? {
        guard canPush(workspace), let branch = workspace.branch, Self.isUnnamed(branch) else { return nil }
        let types = project?.app?.settings.branchTypes ?? BranchName.defaultTypes
        let type = types.contains(Self.defaultBranchType) ? Self.defaultBranchType : types.first
        let title = project?.tab(for: workspace)?.agentPane?.sessionTitle
        let slug = title.map { BranchName.slug(from: $0) } ?? ""
        return BranchProposal(
            current: branch,
            type: type,
            name: slug.isEmpty ? branch : slug,
            sessionTitle: slug.isEmpty ? nil : title
        )
    }

    /// Checks whether `name` can be the branch of `workspace` here and on origin.
    ///
    /// A name other than the branch's own must be free locally too, since the branch is renamed to it.
    /// A taken name comes with a free one next to it, such as `feature/login-redirect-2`.
    package func checkBranchName(_ name: String, for workspace: WorkspaceModel) async -> PushNameCheck {
        guard !name.isEmpty, BranchName.isValid(name) else { return .invalid }
        if name == mainBranch { return .mainBranch }
        let renames = name != workspace.branch
        do {
            if renames, try await isTakenLocally(name) {
                return .takenLocally(suggestion: try await freeName(near: name))
            }
            if try await isTakenOnOrigin(name) {
                return .takenOnOrigin(suggestion: try await freeName(near: name))
            }
            return .free
        } catch {
            Self.log.error("Checking a branch name failed: \(String(describing: error), privacy: .private)")
            // Push and rename check again and fail on their own; the dialog must not block on this.
            return .free
        }
    }

    private func isTakenLocally(_ name: String) async throws -> Bool {
        guard let project else { return false }
        return try await project.services.git.branchExists(name, in: project.project.root)
    }

    private func isTakenOnOrigin(_ name: String) async throws -> Bool {
        guard let project else { return false }
        return try await project.services.git.remoteBranchExists(name, remote: "origin", in: project.project.root)
    }

    /// Returns `name-2`, `name-3`… up to `name-9`, the first free here and on origin.
    private func freeName(near name: String) async throws -> String? {
        for number in 2...9 {
            let candidate = "\(name)-\(number)"
            let taken = try await isTakenLocally(candidate)
            if !taken, try await !isTakenOnOrigin(candidate) { return candidate }
        }
        return nil
    }

    /// Why `name` cannot be the workspace's branch for its first push, `nil` when it can.
    private func branchNameProblem(_ name: String, for workspace: WorkspaceModel) async -> String? {
        await checkBranchName(name, for: workspace).problem(for: name)
    }

    /// Renames the workspace's local branch to `name` unless it has that name, after checking the name
    /// is free here and on origin; returns why it did not, `nil` when the branch is called `name`.
    private func rename(_ workspace: WorkspaceModel, from current: String, to name: String) async throws -> String? {
        guard let project else { throw CancellationError() }
        if let problem = await branchNameProblem(name, for: workspace) { return problem }
        guard name != current else { return nil }
        // Re-check after await: the workspace may have been deleted or switched branches meanwhile.
        guard isCurrent(workspace), workspace.branch == current else {
            return "\(workspace.name) changed meanwhile. Try again."
        }
        try await project.services.git.renameBranch(current, to: name, in: workspace.path)
        workspace.update(branch: name)
        return nil
    }

    /// Gives a not yet pushed branch its name, here and on origin, then pushes it and sets the upstream.
    ///
    /// The name must be free locally and on origin; the local branch is renamed (`git branch -m`) before
    /// the push, so the branch has one name in both places.
    ///
    /// - Parameters:
    ///   - workspace: The workspace whose branch is pushed.
    ///   - type: Branch type, such as `feature`; `nil` for none.
    ///   - name: The rest of the name; it is made a slug.
    /// - Returns: True when the branch went to origin.
    @discardableResult
    package func renameAndPush(_ workspace: WorkspaceModel, type: String?, name: String) async -> Bool {
        guard canPush(workspace), !isRunning else { return false }
        let newName = BranchName.compose(type: type, name: name)
        isRunning = true
        defer { isRunning = false }
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return false
            }
            if let upstream = facts.status.upstream {
                let remote = ReviewNaming.remoteBranch(fromUpstream: upstream)
                notice = .failure(title: "Not renamed", detail: "\(branch) is on origin as \(remote) already.")
                return false
            }
            if let problem = try await rename(workspace, from: branch, to: newName) {
                notice = .failure(title: "Not pushed", detail: problem)
                return false
            }
            try await pushBranch(newName, as: newName, in: workspace)
            notice = .pushed(remoteBranch: newName, localBranch: newName, workspace: workspace.path)
            if target === workspace { reload() }
            return true
        } catch {
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
            return false
        }
    }

    /// Pushes a workspace branch to origin under its own name and sets the upstream.
    ///
    /// A first push of a `ws-N` branch, or under a name origin already uses, opens Create pull request
    /// instead, where the branch gets its name.
    package func push(_ workspace: WorkspaceModel) async {
        guard canPush(workspace), !isRunning else { return }
        isRunning = true
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                isRunning = false
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let remote = remoteBranch(of: workspace, upstream: facts.status.upstream)
            if facts.status.upstream == nil {
                let problem =
                    Self.isUnnamed(branch)
                    ? "\(branch) has no name yet." : await branchNameProblem(remote, for: workspace)
                if let problem {
                    isRunning = false
                    notice = .failure(title: "Not pushed", detail: problem + " Pick a name for it.")
                    await beginPullRequest(workspace)
                    return
                }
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
        guard canPush(workspace), let project, openPullRequest(of: workspace) == nil else { return }
        do {
            let base = baseBranch(of: workspace)
            let facts = try await copyFacts(of: workspace, base: base)
            guard let branch = facts.branch else {
                notice = .failure(title: "No pull request", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let isPushed = facts.status.upstream != nil
            let proposal = isPushed ? nil : proposedBranchName(for: workspace)
            let remote = proposal?.branch ?? remoteBranch(of: workspace, upstream: facts.status.upstream)
            let prefix = project.app?.settings.branchPrefix ?? Settings.legacyBranchPrefix
            let owned = Set(project.agentWorktrees.values.flatMap(\.self).compactMap(\.branch))
            // Workspace branches no longer carry a prefix: the ones checked out in workspaces are left out too.
            let workspaceBranches = Set(project.workspaces.compactMap(\.branch))
            let refs = await project.branchRefs().filter { ref in
                !Self.isAgentBranch(ref, owned: owned) && !(ref.kind == .local && workspaceBranches.contains(ref.name))
            }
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
                        isPushed: isPushed,
                        title: title,
                        body: ReviewNaming.pullRequestBody(commits: facts.commits),
                        bases: Self.bases(refs, prefix: prefix, main: base, excluding: remote),
                        defaultBase: base,
                        repository: repository,
                        proposal: proposal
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
    /// A branch that is not pushed yet takes `remoteBranch` as its one name: the local branch is renamed
    /// to it first when it differs, after checking it is free here and on origin.
    ///
    /// - Parameters:
    ///   - remoteBranch: The branch's name here and on origin; used only when the branch is not pushed yet.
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
                    head == baseName
                    ? "\(head) is the base of the pull request."
                    : try await rename(workspace, from: facts.localBranch, to: head)
                if let problem {
                    notice = .failure(title: "Pick another name", detail: problem)
                    return
                }
                updatePullRequestFacts(generation) { $0.localBranch = head }
            }
            let local = facts.isPushed ? facts.localBranch : head
            try await pushBranch(local, as: head, in: workspace)
            if !facts.isPushed { updatePullRequestFacts(generation) { $0.isPushed = true } }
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

    /// Keeps the open Create pull request dialog's facts in step after a rename or a push, so a retry
    /// after a failure starts from where the branch is now; the dialog itself stays as the user left it.
    private func updatePullRequestFacts(_ generation: Int, _ change: (inout PullRequestFacts) -> Void) {
        guard dialogGeneration == generation, case .pullRequest(var facts) = dialog else { return }
        change(&facts)
        facts.remoteBranch = facts.localBranch
        facts.proposal = nil
        dialog = .pullRequest(facts)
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
