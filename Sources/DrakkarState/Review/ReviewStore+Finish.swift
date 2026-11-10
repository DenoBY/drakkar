import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What a pull request look-up asked `gh` about: the same again needs no new look-up for a while.
nonisolated struct PullRequestLookup: Sendable, Hashable {
    /// The copy, by ``ReviewStore/key(_:)``.
    var copy: String
    /// The branch on origin.
    var branch: String
    /// The commit on origin, when it is known.
    var pushedHead: String?
    var behind: Int
}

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

    /// How long the pull request found for a branch stands before `gh` is asked again.
    static let pullRequestEvery: Duration = .seconds(60)

    /// Looks up the pull request of a pushed branch: a workspace shows it in the header, and its target
    /// becomes the base of any copy's "vs".
    func loadPullRequest(of workspace: WorkspaceModel, facts: CopyFacts) {
        guard let upstream = facts.status.upstream, let github = services?.github else { return }
        let branch = ReviewNaming.remoteBranch(fromUpstream: upstream)
        let key = Self.key(workspace)
        let lookup = PullRequestLookup(
            copy: key,
            branch: branch,
            // Known only while nothing is waiting to be pushed: the tip on origin is then HEAD.
            pushedHead: facts.status.ahead == 0 ? facts.status.head : nil,
            behind: facts.status.behind
        )
        // Every write in the copy reads the changes again; `gh` is asked again only when the branch or
        // what is on origin changed, or a while later, and a look-up still running is not cut short.
        if let last = pullRequestLookup, last.of == lookup, ContinuousClock.now - last.started < Self.pullRequestEvery {
            return
        }
        pullRequestLookup = (lookup, .now)
        pullRequestTask?.cancel()
        pullRequestTask = Task { [weak self] in
            do {
                let found = try await github.pullRequest(
                    forBranch: branch,
                    head: lookup.behind == 0 ? lookup.pushedHead : nil,
                    in: workspace.path
                )
                guard let self, !Task.isCancelled else { return }
                if let found, !workspace.isMain { self.pullRequests[key] = ReviewPullRequest(found) }
                self.usePullRequestBase(found, of: workspace)
            } catch {
                // No gh, signed out or offline: no PR chip, and the base is found without it.
                Self.log.debug("No pull request info: \(String(describing: error), privacy: .private)")
            }
        }
    }

    // MARK: - Merge

    /// Where Merge of `workspace` goes.
    ///
    /// It is its parent workspace's branch while that workspace is there, else the branch it was made from
    /// (``ProjectStore/mergeTarget(of:)``). Menus title Merge with its ``MergeTarget/name``.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        project?.mergeTarget(of: workspace)
            ?? MergeTarget(branch: mainBranch, folder: workspace.path, isParent: false)
    }

    /// The message of the merge commit the open Merge dialog makes; empty while no Merge dialog is open.
    ///
    /// It starts as ``ChildMergeMessage`` and the dialog edits it; a blank one leaves git's own.
    package var mergeMessage: String {
        get {
            guard case .merge(let facts) = dialog else { return "" }
            return facts.message
        }
        set {
            guard case .merge(var facts) = dialog else { return }
            facts.message = newValue
            dialog = .merge(facts)
        }
    }

    /// The message of the commit a squash in the open Merge dialog makes; empty while none is open.
    ///
    /// It starts titled after the session with the task at the end; a blank one gets that text back.
    package var squashMessage: String {
        get {
            guard case .merge(let facts) = dialog else { return "" }
            return facts.squashMessage
        }
        set {
            guard case .merge(var facts) = dialog else { return }
            facts.squashMessage = newValue
            dialog = .merge(facts)
        }
    }

    /// The squash commit's message before any edit.
    func defaultSquashMessage(of workspace: WorkspaceModel, commits: [Commit], branch: String, task: String?)
        -> String
    {
        let title = project?.tab(for: workspace)?.agentPane?.sessionTitle
        let message = ReviewNaming.squashMessage(title: title, commits: commits, branch: branch)
        return ChildMergeMessage.appendingTask(task, to: message)
    }

    /// Asks the workspace's agent to bring the target in and resolve the conflicts, then shows its tab.
    ///
    /// Synced files get the target's lines between conflict markers first, as `merge_workspace` gives
    /// them, so the agent settles them in the files; when that fails nothing is sent and the project's notice
    /// says why.
    package func askAgentToResolve() async {
        guard case .conflict(let facts) = dialog, let project, !isRunning else { return }
        // A project of a workspace of several repositories has no agent of its own: the workspace's resolves.
        let holder = facts.group ?? facts.workspace
        guard let pane = runningAgent(of: holder), project.tab(of: pane) != nil else {
            tellAgentNotRunning(in: holder)
            return
        }
        closeDialog()
        var marked: [String] = []
        let synced = facts.files.filter(\.isAgentFile).map(\.path)
        if !synced.isEmpty {
            isRunning = true
            let written = await joinIntoWorkspace(synced, of: facts.workspace)
            isRunning = false
            guard let written else { return }
            marked = written
        }
        // Re-check after await: the agent may have exited or its tab closed meanwhile.
        guard pane.exit == nil, let tab = project.tab(of: pane) else {
            tellAgentNotRunning(in: holder)
            return
        }
        let prompt = ReviewNaming.resolvePrompt(
            branch: facts.branch,
            target: facts.target,
            files: facts.files,
            marked: marked,
            in: facts.workspace.path
        )
        project.activate(tab)
        if center?.sendToAgent?(project, pane, prompt) != true {
            notice = .failure(title: "Not sent", detail: "The terminal of \(holder.name) is not ready yet.")
        }
    }

    private func tellAgentNotRunning(in workspace: WorkspaceModel) {
        let agent = AgentKind.defaultAgent.name
        notice = .failure(
            title: "\(agent) is not running",
            detail: "Start \(agent) in \(workspace.name), then ask again."
        )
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
    /// A name other than the branch's own must be free locally too, since the branch is renamed to it. In a
    /// workspace of several repositories it must be free in every project, and a taken one names the project.
    /// A taken name comes with a free one next to it, such as `feature/login-redirect-2`.
    package func checkBranchName(_ name: String, for workspace: WorkspaceModel) async -> PushNameCheck {
        guard let project else { return .free }
        let places =
            isGroup(workspace)
            ? project.groupMembers(of: workspace).map { member in
                BranchNamePlace(
                    project: member.place.name,
                    folder: member.place.folder,
                    mainBranch: member.store.main.branch,
                    checksOrigin: true
                )
            }
            : [BranchNamePlace(project: nil, folder: project.project.root, mainBranch: mainBranch, checksOrigin: true)]
        return await project.checkBranchName(name, renaming: workspace.branch, in: places)
    }

    /// Why `name` cannot be the workspace's branch for its first push, `nil` when it can.
    func branchNameProblem(_ name: String, for workspace: WorkspaceModel) async -> String? {
        await checkBranchName(name, for: workspace).problem(for: name)
    }

    /// Why a rename did not happen.
    enum RenameStop {
        /// The name cannot be used, or the workspace changed meanwhile.
        case name(String)
        /// The branch is in use: ``renameRefusal(of:)``.
        case busy(String)
    }

    /// Returns why the branch of `workspace` must not be renamed now, `nil` when it may
    /// (``ProjectStore/renameRefusal(of:)``).
    package func renameRefusal(of workspace: WorkspaceModel) -> String? {
        project?.renameRefusal(of: workspace)?.sentence
    }

    /// Renames the workspace's local branch to `name` unless it has that name, after checking the name
    /// is free here and on origin and the branch is not in use; returns why it did not, `nil` when the
    /// branch is called `name`.
    private func rename(_ workspace: WorkspaceModel, from current: String, to name: String) async throws
        -> RenameStop?
    {
        guard let project else { throw CancellationError() }
        if let problem = await branchNameProblem(name, for: workspace) { return .name(problem) }
        guard name != current else { return nil }
        // Re-check after await: the workspace may have been deleted or switched branches meanwhile, or
        // its agent woken up.
        guard isCurrent(workspace), workspace.branch == current else {
            return .name("\(workspace.name) changed meanwhile. Try again.")
        }
        if let refusal = renameRefusal(of: workspace) { return .busy(refusal) }
        try await project.renameBranch(of: workspace, from: current, to: name)
        return nil
    }

    /// Gives a not yet pushed branch its name, here and on origin, then pushes it and sets the upstream.
    ///
    /// The name must be free locally and on origin; the local branch is renamed (`git branch -m`) before
    /// the push, so the branch has one name in both places. A workspace of several repositories renames it in
    /// every project, all or none, then pushes each project with commits.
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
        // A workspace of several repositories renames the branch in every project first.
        if isGroup(workspace) { return await pushGroup(workspace, renamingTo: newName) }
        if let stopped = stoppedRefusal(of: workspace, title: "Not pushed") {
            notice = stopped
            return false
        }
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
            switch try await rename(workspace, from: branch, to: newName) {
            case .name(let problem)?:
                notice = .failure(title: "Not pushed", detail: problem)
                return false
            case .busy(let refusal)?:
                notice = .failure(title: "Not renamed", detail: refusal)
                return false
            case nil:
                break
            }
            try await pushBranch(newName, as: newName, in: workspace)
            notice = .pushed(
                remoteBranch: newName,
                localBranch: newName,
                workspace: workspace.path
            )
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
        if isGroup(workspace) {
            await pushGroup(workspace)
            return
        }
        if let stopped = stoppedRefusal(of: workspace, title: "Not pushed") {
            notice = stopped
            return
        }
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
            notice = .pushed(
                remoteBranch: remote,
                localBranch: branch,
                workspace: workspace.path
            )
            if target === workspace { reload() }
        } catch {
            isRunning = false
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
        }
    }

    /// The notice that refuses a push or a pull request while a merge or rebase stopped in the workspace;
    /// `nil` when none did.
    private func stoppedRefusal(of workspace: WorkspaceModel, title: String) -> ReviewNotice? {
        workspace.stoppedOperation.map { .failure(title: title, detail: FinishBlock.stopped($0).reason + ".") }
    }

    private func pushBranch(_ branch: String, as remote: String, in workspace: WorkspaceModel) async throws {
        guard let project else { return }
        try await project.services.git.push(
            PushRequest(branch: branch, remoteBranch: remote, setUpstream: true),
            in: workspace.path
        )
    }

    static func pushMessage(_ error: any Error) -> String {
        switch error {
        case GitError.pushRejected(.needsUpdate), GitError.pushRejected(.staleLease):
            "origin has commits this branch does not have. Bring them in first, then push again."
        default:
            // A refusal of origin's own reads as everywhere else: in origin's words.
            ProjectStore.message(of: error)
        }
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
        if isGroup(workspace) {
            await beginGroupPullRequests(workspace)
            return
        }
        guard canPush(workspace), let project, openPullRequest(of: workspace) == nil else { return }
        if let stopped = stoppedRefusal(of: workspace, title: "No pull request") {
            notice = stopped
            return
        }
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
            let refs = await project.branchRefs()
            let repository = await originName()
            let title =
                project.tab(for: workspace)?.agentPane?.sessionTitle
                ?? (facts.commits.count == 1 ? facts.commits[0].subject : workspace.name)
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            github = .checking
            // Shown once gh answers, if it does soon: a red line coming after the dialog opened would grow it.
            let checking = Task { await checkGitHub(in: workspace.path) }
            await DialogOpening.wait(for: checking)
            guard isCurrent(workspace) else { return }
            show(
                .pullRequest(
                    PullRequestFacts(
                        workspace: workspace,
                        localBranch: branch,
                        remoteBranch: remote,
                        isPushed: isPushed,
                        title: title,
                        body: ReviewNaming.pullRequestBody(commits: facts.commits),
                        bases: Self.pullRequestBases(refs, busy: project.busyBranches, main: base, excluding: remote),
                        defaultBase: base,
                        repository: repository,
                        proposal: proposal
                    )
                )
            )
            await checking.value
        } catch {
            notice = .failure(title: "No pull request", detail: ProjectStore.message(of: error))
        }
    }

    /// The base list of the Create pull request dialog: free branches (``freeRefs(_:busy:)``) with `main`.
    ///
    /// `main` stays even when it is busy: a child workspace's pull request goes into its parent's branch,
    /// checked out in the parent workspace.
    static func pullRequestBases(
        _ refs: [BranchRef],
        busy: BusyBranches,
        main: String,
        excluding remote: String
    ) -> [BaseBranch] {
        var busy = busy
        busy.workspaces.remove(main)
        return bases(freeRefs(refs, busy: busy), main: main, excluding: remote)
    }

    /// Branches a pull request can go into: `main` first, other local branches, then origin's without
    /// `remote`; busy ones are already left out of `refs` by ``freeRefs(_:busy:)``.
    static func bases(_ refs: [BranchRef], main: String, excluding remote: String) -> [BaseBranch] {
        let local = refs.filter { $0.kind == .local }
        let remotes = refs.filter { ref in
            guard ref.kind == .remote, !ref.name.hasSuffix("/HEAD") else { return false }
            return ReviewNaming.remoteBranch(fromUpstream: ref.name) != remote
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
    func originName(in folder: URL? = nil) async -> String? {
        guard let project else { return nil }
        do {
            let url = try await project.services.git.remoteURL(name: "origin", in: folder ?? project.project.root)
            return url.map(ReviewNaming.displayName(ofRemoteURL:))
        } catch {
            Self.log.error("Reading origin's URL failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Pushes the branch if needed, then opens the pull request through `gh`.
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
                let stop: RenameStop? =
                    head == baseName
                    ? .name("\(head) is the base of the pull request.")
                    : try await rename(workspace, from: facts.localBranch, to: head)
                switch stop {
                case .name(let problem)?:
                    notice = .failure(title: "Pick another name", detail: problem)
                    return
                case .busy(let refusal)?:
                    notice = .failure(title: "Not renamed", detail: refusal)
                    return
                case nil:
                    break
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

    static func gitHubMessage(_ error: any Error) -> String {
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
