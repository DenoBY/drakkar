import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization

@testable import DrakkarState

/// What the Review fakes answer: changed files, commits, the merge outcome, what was asked of them.
struct ReviewRepository: Sendable {
    var workspaces: [String] = ["fix"]
    var diffs: [FileDiff] = []
    var untracked: [String] = []
    /// Agents' copies of the main checkout, by folder name, under `.claude/worktrees`.
    var agentCopies: [String] = []
    /// Paths of worktrees nested in the main checkout, which git lists as untracked folders.
    var nestedInMain: [String] = []
    /// Tracked files git status lists as changed but not committed.
    var uncommitted: [FileChange] = []
    var commits: [Commit] = []
    var upstream: String?
    var mergeOutcome = MergeOutcome.merged(head: "merged", uncommitted: .nothingToRestore)
    var heads: [String: String] = [:]
    var refs: [BranchRef] = []
    var pushes: [PushRequest] = []
    var merges: [(branch: String, strategy: MergeStrategy)] = []
    var removed: [(path: URL, branch: BranchChoice)] = []
    var rollbacks: [RollbackCall] = []
    var added: [String] = []
    var trashed: [URL] = []
    /// What every file of a working copy reads as.
    var fileText = "one\ntwo\n"
    /// Bytes of files by name that read as something other than `fileText`.
    var fileBytes: [String: Data] = [:]
    /// Names of files that are not on disk: reading one finds nothing.
    var missingFiles: Set<String> = []
    /// Sizes of files by name; a file not in it has no known size.
    var fileSizes: [String: Int] = [:]
    /// Names of the files read, in order.
    var fileReads: [String] = []
    /// Block rollbacks asked for, and how each ends.
    var blockRollbacks: [BlockRollbackRequest] = []
    var blockOutcome = BlockRollbackOutcome.rolledBack(index: .untouched)
    /// What the block rollback throws instead, when set.
    var blockError: BlockRollbackError?
    /// What claude does in the workspace while the merge runs: new untracked files and branch tips.
    var untrackedDuringMerge: [String] = []
    var headsDuringMerge: [String: String] = [:]
    /// Untracked files claude writes when the worktree list is first read after a merge, past every earlier check.
    var untrackedOnRemovalRead: [String] = []
    /// Commits of the branch still outside main after the merge.
    var commitsAfterMerge: [Commit]?
    /// The branch `origin/HEAD` points to.
    var defaultBranch: String?
    /// What every commit count answers, and the revisions it was asked for.
    var ahead = 0
    /// What a commit count in one copy answers instead of ``ahead``, by folder name.
    var aheadByCopy: [String: Int] = [:]
    var counted: [String] = []
    /// Targets of the diffs read, in order.
    var diffTargets: [DiffTarget] = []
    /// What a diff of the given paths answers instead of ``diffs``, as git pairing renames among them.
    var diffOfPaths: (@Sendable ([String]) -> [FileDiff])?
    /// What a commit changed, by hash: the diff of `.commit(hash)` answers it instead of ``diffs``.
    var commitDiffs: [String: [FileDiff]] = [:]
    /// Files as a commit left them, by `hash:path`.
    var commitFiles: [String: String] = [:]
    /// Commits the repository no longer has, by hash: `revision` finds none of them.
    var missingCommits: Set<String> = []
    var tips: [String: String] = [:]
    var goneAtCommit: Set<String> = []
    /// Branches by folder name, for copies whose branch is not `worktree-<folder>`.
    var branches: [String: String] = [:]
    /// Untracked files of one copy, by folder name, on top of ``untracked``.
    var untrackedByCopy: [String: [String]] = [:]
    /// The workspace each agent's copy belongs to, by folder name; the main checkout without one.
    var agentParents: [String: String] = [:]
    /// Locks of agents' copies, by folder name.
    var locks: [String: WorktreeLock] = [:]
    /// What keeps a copy busy, by folder name.
    var busy: [String: [BusyReason]] = [:]
    /// Commits only on a branch, by branch.
    var uniqueCommits: [String: Int] = [:]
    /// How the teardown ends when a removal runs one.
    var teardown: SetupOutcome = .finished(ProcessResult(status: 0))
    /// Every removal plan the executor got, in order.
    var plans: [[RemovalStep]] = []
    /// Local and origin branches the name checks find.
    var localBranches: Set<String> = []
    var remoteBranches: Set<String> = []
    /// Renames as `old -> new`.
    var renames: [String] = []
    /// Runs once, after the next worktree list is read and before it is returned.
    var afterInventoryRead: (@Sendable () async -> Void)?
    /// The merge or rebase stopped in each copy, by folder name.
    var operations: [String: GitOperation] = [:]
    /// What a merge or rebase started in a copy stops on; it goes through without one.
    var operationAfterStart: GitOperation?
    /// What starting a merge or rebase throws instead, as git refusing over an untracked file.
    var startError: GitError?
    /// What Continue and Skip leave stopped; nothing when unset.
    var operationAfterContinue: GitOperation?
    var operationAfterSkip: GitOperation?
    /// The operations git was asked for, in order: `merge main in fix`, `rebase main in fix`,
    /// `accept incoming a.py,b.py`, `resolve a.py`, `continue`, `skip`, `abort`.
    var operationCalls: [String] = []
    /// What each unmerged file's sides did, by path; both modified for a path not set.
    var unmergedFiles: [String: UnmergedFile] = [:]
    /// The sides of unmerged files in the index, by stage and then path.
    var stageBlobs: [Int: [String: Data]] = [:]
    /// The contents `resolve` wrote, by path.
    var resolvedContents: [String: Data] = [:]
    /// The work tree's files as `workTreeContents` reads them, by path; `resolve` writes only over the bytes
    /// the caller read.
    var workTree: [String: Data] = [:]
    /// What `changesSinceStop` answers; `nil` fails as git would.
    var changesSinceStop: [String]? = []
    /// The files git's trial merge finds in conflict.
    var trialConflicts: [String] = []
    /// What `merge` throws before it merges anything; `nil` merges.
    var mergeError: GitError?
    /// What `conflictDetails` reads for a conflict no edit resolves, by path; one not set reads both sides
    /// changed and nothing lost.
    var conflictDetails: [String: ConflictDetails] = [:]
    /// Why the next choice that resolves a conflict is refused; `nil` lets it through.
    var choiceFailure: GitError?
    /// What a choice that goes through comes to.
    var choiceOutcome = ConflictChoiceOutcome.resolved
    /// The configured remotes.
    var remotes = ["origin"]
    /// `branch.<name>.pushRemote` or `remote.pushDefault`, and `push.default`.
    var pushRemote: String?
    var pushDefault: String?
    /// What a workspace's branch was created from, as its reflog says.
    var createdFrom: String?
}

/// A rollback git was asked for.
struct RollbackCall: Sendable {
    var paths: [String]
    var revision: String
    var deletingAdded: Bool
    var folder: URL
}

/// Upstream, remotes and push config of the repository ``ReviewGit`` fakes.
///
/// A workspace's upstream is ``ReviewRepository/upstream``; a name without a known remote is a local branch (`.`).
struct ReviewDetails: GitDetails {
    let git: ReviewGit

    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? {
        let state = git.state.withLock { $0 }
        let isMain = repository.lastPathComponent == git.root.lastPathComponent
        guard let name = isMain ? "origin/main" : state.upstream else { return nil }
        return GitParser.remoteBranch(name, remotes: state.remotes) ?? UpstreamRef(remote: ".", branch: name)
    }
    func remotes(in repository: URL) async throws -> [String] { git.state.withLock { $0.remotes } }
    func pushRemote(of branch: String, in repository: URL) async throws -> String? {
        git.state.withLock { $0.pushRemote }
    }
    func pushDefault(in repository: URL) async throws -> String? { git.state.withLock { $0.pushDefault } }
    func createdFrom(_ branch: String, in repository: URL) async throws -> String? {
        git.state.withLock { $0.createdFrom }
    }

    func commitMessage(of commit: String, in repository: URL) async throws -> String { "" }
    func branches(containing commit: String, in repository: URL) async throws -> [String] { [] }
    func userName(in repository: URL) async throws -> String? { nil }
    func userEmail(in repository: URL) async throws -> String? { nil }
    func trackedFiles(in repository: URL) async throws -> [String] { [] }
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] { [] }
    func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]? { [] }
    func unpushedCommits(of tip: String, in repository: URL) async throws -> [String] { [] }
    func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges] {
        [:]
    }
    func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]
    { [:] }
}

/// Git for Review tests: one project at `root` with workspaces in `.worktrees`.
final class ReviewGit: GitClient, Sendable {
    let state: Mutex<ReviewRepository>
    let root: URL
    /// Calls held back until released, by name: `refs`.
    let heldCalls = HeldReads()

    init(root: URL, state: ReviewRepository) {
        self.root = root
        self.state = Mutex(state)
    }

    func repositoryRoot(containing folder: URL) async throws -> URL? { root }
    func initRepository(at folder: URL) async throws {}
    func hasCommits(in repository: URL) async throws -> Bool { true }
    func gitPath(_ path: String, in repository: URL) async throws -> URL { root.appending(path: ".git/\(path)") }

    func status(in repository: URL) async throws -> StatusSnapshot {
        let state = self.state.withLock { $0 }
        let isMain = repository.lastPathComponent == root.lastPathComponent
        let name = repository.lastPathComponent
        let branch = state.branches[name] ?? (isMain ? "main" : "worktree-\(name)")
        let untracked = state.untracked + (state.untrackedByCopy[name] ?? [])
        let changes = state.uncommitted + untracked.map { FileChange(path: $0, kind: .untracked) }
        return StatusSnapshot(
            branch: branch,
            head: state.heads[repository.lastPathComponent] ?? "head-\(repository.lastPathComponent)",
            upstream: isMain ? "origin/main" : state.upstream,
            changes: changes
        )
    }

    func diff(_ target: DiffTarget, paths: [String], contextLines: Int, in repository: URL) async throws -> [FileDiff] {
        await heldCalls.pass("diff")
        return state.withLock {
            $0.diffTargets.append(target)
            if case .commit(let hash) = target, let changed = $0.commitDiffs[hash] { return changed }
            if case .commitAgainst(let hash, _) = target, let changed = $0.commitDiffs[hash] { return changed }
            return $0.diffOfPaths?(paths) ?? $0.diffs
        }
    }

    func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        state.withLock { $0.diffs }.map {
            let file = ReviewFile($0)
            return DiffStat(path: file.path, additions: file.additions, deletions: file.deletions)
        }
    }

    func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? { "base-\(first)" }

    func revision(_ name: String, in repository: URL) async throws -> String? {
        let (missing, tip) = state.withLock { ($0.missingCommits, $0.tips[name]) }
        return missing.contains { name.hasPrefix($0) } ? nil : tip ?? "base-\(name)"
    }

    func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        state.withLock {
            $0.counted.append(revisions)
            return $0.aheadByCopy[repository.lastPathComponent] ?? $0.ahead
        }
    }

    func defaultBranch(remote: String, in repository: URL) async throws -> String? {
        state.withLock { $0.defaultBranch }
    }
    func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] { state.withLock { $0.commits } }
    func refs(in repository: URL) async throws -> [BranchRef] {
        await heldCalls.pass("refs")
        return state.withLock { $0.refs }
    }

    func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        if case .stage(let stage) = revision, let blobs = state.withLock({ $0.stageBlobs[stage] }) {
            return blobs[path]
        }
        if case .ref(let hash) = revision, state.withLock({ $0.goneAtCommit.contains("\(hash):\(path)") }) {
            return nil
        }
        if case .ref(let hash) = revision, let text = state.withLock({ $0.commitFiles["\(hash):\(path)"] }) {
            return Data(text.utf8)
        }
        return Data("a\n<<<<<<< ours\nb\n=======\nc\n>>>>>>> theirs\n".utf8)
    }

    func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String { "c" }
    func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws {
        let call = RollbackCall(paths: paths, revision: revision, deletingAdded: deletingAdded, folder: repository)
        state.withLock { $0.rollbacks.append(call) }
    }

    func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await fileContents(path, at: revision, in: repository)
    }

    func add(paths: [String], in repository: URL) async throws { state.withLock { $0.added += paths } }
    func stage(_ contents: Data, at path: String, in repository: URL) async throws {}
    func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {}
    func checkout(_ branch: String, track: Bool, in repository: URL) async throws {}
    func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {}
    func deleteBranch(_ name: String, at tip: String, in repository: URL) async throws {}
    func setTracking(_ tracking: BranchTracking, of name: String, in repository: URL) async throws {}
    func fetch(in repository: URL) async throws {}
    func cloneWithoutCheckout(_ url: String, into folder: URL) async throws {}
    func treeSize(in repository: URL, stoppingPast limit: GitTreeSize) async throws -> GitTreeSize {
        GitTreeSize(files: 0, bytes: 0)
    }
    func checkoutHead(in repository: URL) async throws {}
    func pull(_ mode: PullMode, from source: UpstreamRef?, in repository: URL) async throws -> UncommittedRestore {
        .nothingToRestore
    }
    func update(_ mode: PullMode, onto upstream: String, in repository: URL) async throws -> UncommittedRestore {
        .nothingToRestore
    }
    func push(_ request: PushRequest, in repository: URL) async throws { state.withLock { $0.pushes.append(request) } }
    func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws {}

    func remoteURL(name: String, in repository: URL) async throws -> String? {
        name == "origin" ? "git@github.com:o/r.git" : nil
    }

    func checkMerge(_ branch: String, into target: String, in repository: URL) async throws -> MergeTreeResult {
        MergeTreeResult(tree: "tree", conflictedPaths: state.withLock { $0.trialConflicts })
    }

    func holdsPatches(_ target: String, of revision: String, in repository: URL) async throws -> Bool { false }

    func merge(
        _ branch: String,
        named name: String,
        strategy: MergeStrategy,
        uncommitted: MergeUncommitted,
        in repository: URL
    ) async throws -> MergeOutcome {
        if let error = state.withLock({ $0.mergeError }) { throw error }
        return state.withLock {
            $0.merges.append((branch, strategy))
            if case .merged = $0.mergeOutcome {
                $0.untracked += $0.untrackedDuringMerge
                $0.heads.merge($0.headsDuringMerge) { _, new in new }
                if let after = $0.commitsAfterMerge { $0.commits = after }
            }
            return $0.mergeOutcome
        }
    }

    func mergeStashReason(_ branch: String, in repository: URL) async throws -> MergeStashReason? { nil }

    func mergeWithoutCheckout(
        _ branch: String,
        into target: String,
        at tip: String,
        strategy: MergeStrategy,
        in repository: URL
    ) async throws -> MergeOutcome {
        try await merge(branch, named: branch, strategy: strategy, uncommitted: .leftInPlace, in: repository)
    }

    func restoreUncommitted(_ stash: String, in repository: URL) async throws -> UncommittedRestore { .restored }

    func undoMerge(into branch: String, merged: String, previous: String, in repository: URL) async throws
        -> MergeUndo
    { .undone }

    func operationInProgress(in repository: URL, status: StatusSnapshot?) async throws -> GitOperation? {
        state.withLock { $0.operations[repository.lastPathComponent] }
    }

    func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String] {
        guard let changes = state.withLock({ $0.changesSinceStop }) else {
            throw GitError.commandFailed(command: "diff", status: 128, message: "fatal: unable to read index")
        }
        return changes
    }

    func abort(_ operation: GitOperation, in repository: URL) async throws {
        try step("abort", of: operation, in: repository) { _ in nil }
    }

    func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        try step("continue", of: operation, in: repository) { state throws(GitError) in
            if let current = state.operations[repository.lastPathComponent], current.hasConflicts {
                throw GitError.unresolvedConflicts(paths: current.conflictedPaths)
            }
            return state.operationAfterContinue
        }
    }

    func skip(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        try step("skip", of: operation, in: repository) { $0.operationAfterSkip }
    }

    /// Runs Abort, Continue or Skip on the stop in `repository` when it is `operation`; `next` gives the stop
    /// left after it.
    @discardableResult
    private func step(
        _ call: String,
        of operation: GitOperation,
        in repository: URL,
        next: (inout ReviewRepository) throws(GitError) -> GitOperation?
    ) throws -> GitOperation? {
        try state.withLock { state throws(GitError) in
            state.operationCalls.append(call)
            let name = repository.lastPathComponent
            guard let current = state.operations[name], current.isSameStop(as: operation) else {
                throw GitError.operationChanged(noun: operation.kind.noun)
            }
            state.operations[name] = try next(&state)
            return state.operations[name]
        }
    }

    func startMerge(_ target: String, in repository: URL) async throws -> OperationStart {
        try start("merge \(target)", in: repository)
    }

    func startRebase(onto target: String, in repository: URL) async throws -> OperationStart {
        try start("rebase \(target)", in: repository)
    }

    private func start(_ call: String, in repository: URL) throws -> OperationStart {
        try state.withLock { state throws(GitError) in
            let name = repository.lastPathComponent
            state.operationCalls.append("\(call) in \(name)")
            if let current = state.operations[name] {
                throw current.isMerge ? GitError.mergeInProgress : GitError.rebaseInProgress
            }
            if let error = state.startError { throw error }
            state.operations[name] = state.operationAfterStart
            return state.operationAfterStart.map(OperationStart.stopped) ?? .finished
        }
    }

    func unmergedFiles(of operation: GitOperation, in repository: URL) async throws -> [UnmergedFile] {
        state.withLock { state in
            (state.operations[repository.lastPathComponent]?.unmergedPaths ?? []).map {
                state.unmergedFiles[$0] ?? UnmergedFile(path: $0, branch: .modified, incoming: .modified)
            }
        }
    }

    func accept(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL) async throws {
        try resolving(paths, of: operation, in: repository, call: "accept \(side) \(paths.joined(separator: ","))")
    }

    func conflictDetails(_ path: String, of operation: GitOperation, in repository: URL) async throws
        -> ConflictDetails?
    {
        guard let kind = operation.conflictKinds[path] else { return nil }
        if let details = state.withLock({ $0.conflictDetails[path] }) { return details }
        // Both paths of a file against a link are one conflict.
        let paths: [String] =
            if case .fileAgainstLink = kind {
                operation.conflictKinds.filter { $0.value == kind }.keys.sorted()
            } else {
                [path]
            }
        return ConflictDetails(
            kind: kind,
            entries: paths.map { UnmergedEntry(path: $0, code: "UU") },
            branch: .changed(added: 1, removed: 1),
            incoming: .changed(added: 1, removed: 1),
            onDisk: ConflictDisk(workTree: [:])
        )
    }

    func resolve(
        _ details: ConflictDetails,
        choosing choice: ConflictChoice,
        of operation: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome {
        let refusal = state.withLock { state in
            defer { state.choiceFailure = nil }
            return state.choiceFailure
        }
        if let refusal {
            state.withLock { $0.operationCalls.append("refused \(choice)") }
            throw refusal
        }
        try resolving(
            details.paths,
            of: operation,
            in: repository,
            call: "choose \(choice) \(details.paths.joined(separator: ","))"
        )
        return state.withLock { $0.choiceOutcome }
    }

    func workTreeContents(_ path: String, in repository: URL) async -> Data? {
        state.withLock { $0.workTree[path.hasPrefix("./") ? String(path.dropFirst(2)) : path] }
    }

    func resolve(
        _ path: String,
        with contents: Data,
        replacing onDisk: Data?,
        of operation: GitOperation,
        in repository: URL
    ) async throws {
        if state.withLock({ $0.workTree[path] }) != onDisk { throw GitError.changedOnDisk(path: path) }
        try resolving([path], of: operation, in: repository, call: "resolve \(path)")
        state.withLock {
            $0.resolvedContents[path] = contents
            $0.workTree[path] = contents
        }
    }

    /// Takes `paths` out of the stop's unmerged ones, as resolving them does.
    private func resolving(_ paths: [String], of operation: GitOperation, in repository: URL, call: String) throws {
        try state.withLock { state throws(GitError) in
            state.operationCalls.append(call)
            let name = repository.lastPathComponent
            guard var current = state.operations[name], current.isSameStop(as: operation) else {
                throw GitError.operationChanged(noun: operation.kind.noun)
            }
            current.unmergedPaths.removeAll(where: paths.contains)
            current.conflictedPaths.removeAll(where: paths.contains)
            current.terminalPaths.removeAll(where: paths.contains)
            state.operations[name] = current
        }
    }

    func worktrees(in repository: URL) async throws -> [Worktree] { [] }
    func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {}
    func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws {}
    func removeWorktree(at path: URL, ifHeadIs head: String, in repository: URL) async throws {}
    func unlockWorktree(at path: URL, in repository: URL) async throws {}
    func repairWorktree(at path: URL, in repository: URL) async throws {}
    func commonDir(in repository: URL) async throws -> URL { root.appending(path: ".git") }
    func renameBranch(_ name: String, to newName: String, in repository: URL) async throws {
        state.withLock { state in
            state.renames.append("\(name) -> \(newName)")
            let folder = repository.lastPathComponent
            if state.branches[folder] ?? "worktree-\(folder)" == name { state.branches[folder] = newName }
        }
    }

    func branchExists(_ name: String, in repository: URL) async throws -> Bool {
        state.withLock { $0.localBranches.contains(name) }
    }

    func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool {
        state.withLock { $0.remoteBranches.contains(name) }
    }

    func uniqueCommits(branches: [String], in repository: URL) async throws -> Int {
        state.withLock { state in branches.reduce(0) { $0 + (state.uniqueCommits[$1] ?? 0) } }
    }

    func reflogTips(of name: String, in repository: URL) async throws -> [String] { [] }
}

/// Workspaces of the ``ReviewGit`` project; removing one drops it from the list.
final class ReviewWorktrees: WorktreeManager, Sendable {
    let git: ReviewGit

    init(git: ReviewGit) {
        self.git = git
    }

    func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout {
        WorktreeLayout(root: nil, repoKey: project.lastPathComponent)
    }

    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        "ws-9"
    }

    func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? { nil }

    func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? { nil }

    func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {}

    func setStandIn(_ standIn: AgentSeat?, of worktree: URL) async throws {}

    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws -> CreatedWorkspace {
        throw WorktreeError.needsFirstCommit
    }

    func workspaces(in project: URL) async throws -> [Workspace] {
        let state = git.state.withLock { $0 }
        return [Workspace(name: "main", path: project, branch: "main", isMain: true)]
            + state.workspaces.map {
                Workspace(
                    name: $0,
                    path: project.appending(path: ".worktrees/\($0)", directoryHint: .isDirectory),
                    branch: state.branches[$0] ?? "worktree-\($0)",
                    isMain: false
                )
            }
    }

    func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] { [] }

    func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult { PurgeResult() }

    func trashedWorktrees(settings: Settings, projects: [URL]) async -> [TrashedWorktree] { [] }

    func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        var branch = BranchChoice.keep
        for case .deleteBranch(_, let force) in steps {
            branch = force ? .force : .ifMerged
        }
        let teardown = git.state.withLock { state in
            state.plans.append(steps)
            for case .remove(let workspace, _, _) in steps {
                state.removed.append((workspace, branch))
                state.workspaces.removeAll { $0 == workspace.lastPathComponent }
                state.agentCopies.removeAll { $0 == workspace.lastPathComponent }
            }
            return state.teardown
        }
        return RemovalResult(
            steps: steps.map { step in
                switch step {
                case .teardown: RemovalStepResult(step: step, outcome: .teardown(teardown))
                case .keepBranch(_, let commits):
                    RemovalStepResult(step: step, outcome: .keptBranch(uniqueCommits: commits))
                default: RemovalStepResult(step: step, outcome: .done)
                }
            }
        )
    }
}

extension ReviewWorktrees: WorktreeOccupancy {
    func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        let busy = git.state.withLock { $0.busy }
        return Dictionary(
            worktrees.map { ($0.worktree.path, busy[$0.worktree.path.lastPathComponent] ?? []) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func runningProcesses(among pids: Set<Int32>) async -> Set<Int32> {
        pids
    }
}

extension ReviewWorktrees: WorktreeInventory {
    func forgetEntry(gitdir: URL) async throws {}

    func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        let listed = try await workspaces(in: repository).map {
            Worktree(path: $0.path, head: "abc", branch: $0.branch)
        }
        let context = ClassifierContext(
            mainRoot: repository,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot,
            home: repository,
            agents: AgentDefinitions.known.registry
        )
        var entries = WorktreeClassifier.classify(entries: listed, gitdirFacts: [:], context: context)
        let state = git.state.withLock {
            if !$0.merges.isEmpty {
                $0.untracked += $0.untrackedOnRemovalRead
                $0.untrackedOnRemovalRead = []
            }
            return $0
        }
        let owner = AgentWorktreeOwner(agent: "claude", displayName: "Claude", isDisposable: true, locksCopies: true)
        for name in state.agentCopies {
            let path = repository.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
            let parent = state.agentParents[name].map {
                repository.appending(path: ".worktrees/\($0)", directoryHint: .isDirectory)
            }
            entries.append(
                ClassifiedWorktree(
                    worktree: Worktree(path: path, head: "def", branch: state.branches[name] ?? "worktree-\(name)"),
                    kind: .agent(owner),
                    parent: parent ?? repository,
                    lock: state.locks[name]
                )
            )
        }
        let nested = state.nestedInMain.isEmpty ? [:] : [repository: state.nestedInMain]
        let hold = git.state.withLock { state in
            defer { state.afterInventoryRead = nil }
            return state.afterInventoryRead
        }
        await hold?()
        return Inventory(entries: entries, nestedByCopy: nested)
    }
}

/// A project on the Review fakes, with its review store.
@MainActor
struct ReviewHarness {
    let store: AppStore
    let git: ReviewGit
    let center: ReviewCenter
    /// The agents' terminals, which take the text sent.
    let terminals = AgentTerminals()
    let root: URL
    let appState: FakeAppState
    /// Text sent to agents, in order.
    let sent = SentText()
    /// Reads of working-copy files held back until released.
    let heldReads = HeldReads()

    /// Creates the fakes; the same `root`, `appState` and `notes` let a second harness open what the first saved.
    init(
        _ repository: ReviewRepository = ReviewRepository(),
        root: URL? = nil,
        appState: FakeAppState? = nil,
        agentFiles: (any AgentFilesSyncing)? = nil,
        notes: (any ReviewNotesStore)? = nil
    ) {
        self.root = root ?? URL(filePath: "/projects/\(UUID().uuidString)/project", directoryHint: .isDirectory)
        self.appState = appState ?? FakeAppState()
        let root = self.root
        let files = FakeFiles()
        files.add(root, .folder)
        git = ReviewGit(root: root, state: repository)
        let worktrees = ReviewWorktrees(git: git)
        store = AppStore(
            services: StoreServices(
                git: MachineGit(git: git, workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent)),
                worktrees: worktrees,
                adapters: AgentAdapterSet([
                    ClaudeAdapter(
                        locator: FakeLocator(),
                        writeHookFiles: { _, _ in ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json")) }
                    )
                ]),
                hookServer: FakeHookServer(),
                sessions: FakeSessions(),
                settings: FakeSettings(),
                appState: self.appState,
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                folderWatcher: FakeWatcher(),
                files: files,
                agentFiles: agentFiles ?? AgentFilesSync.onThisMac,
                environment: [:],
                inventory: worktrees,
                occupancy: worktrees,
                commandLines: DarwinProcessTable(),
                leftBehind: MachineProcesses.onThisMac(),
                createFolder: { try FolderMaker().make(at: $0) }
            ),
            thisMac: .inProcess(),
            commandShortcut: { _, _ in nil }
        )
        let git = self.git
        let held = heldReads
        center = ReviewCenter(
            services: ReviewServices(
                trash: { url, _ in git.state.withLock { $0.trashed.append(url) } },
                readFile: { url, _ in
                    await held.pass(url.lastPathComponent)
                    return git.state.withLock { state in
                        state.fileReads.append(url.lastPathComponent)
                        if state.missingFiles.contains(url.lastPathComponent) { return nil }
                        return state.fileBytes[url.lastPathComponent] ?? Data(state.fileText.utf8)
                    }
                },
                fileSize: { url, _ in git.state.withLock { $0.fileSizes[url.lastPathComponent] } },
                rollBackBlocks: { request in
                    let (outcome, error) = git.state.withLock { state in
                        state.blockRollbacks.append(request)
                        return (state.blockOutcome, state.blockError)
                    }
                    if let error { throw error }
                    return outcome
                },
                details: ReviewDetails(git: git),
                notes: notes
            ),
            app: store
        )
        // As the app wires it: a project reaches its review before Review was opened.
        store.reviews = center
        let sent = self.sent
        center.delegate = terminals
        terminals.send = { text, pane in
            sent.items.withLock { $0.append(text) }
            sent.panes.withLock { $0.append(pane.id) }
            return true
        }
    }

    /// Opens the project and returns it with its review.
    func open() async -> (ProjectStore, ReviewStore) {
        await store.start(launchDirectory: nil)
        let project = await store.opened(root)
        return (project, center.store(for: project))
    }
}

/// A modified file with one changed line: `old` became `new` at line 2.
func modifiedDiff(_ path: String) -> FileDiff {
    let lines = [
        DiffLine(kind: .context, text: "one", oldNumber: 1, newNumber: 1),
        DiffLine(kind: .removed, text: "old", oldNumber: 2, newNumber: nil),
        DiffLine(kind: .added, text: "new", oldNumber: nil, newNumber: 2),
    ]
    let hunk = Hunk(oldStart: 1, oldCount: 2, newStart: 1, newCount: 2, header: "", lines: lines)
    return FileDiff(change: FileChange(path: path, kind: .modified), hunks: [hunk])
}

func commit(_ hash: String, _ subject: String) -> Commit {
    Commit(hash: hash, parents: [], author: "a", email: "e", date: Date(timeIntervalSince1970: 0), subject: subject)
}

/// Reads of files, by name, that wait until ``release()``.
final class HeldReads: Sendable {
    private struct State {
        var held: Set<String> = []
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// Reads of `name` from now on wait.
    func hold(_ name: String) {
        state.withLock { _ = $0.held.insert(name) }
    }

    /// Reads waiting for a held file.
    var waiting: Int { state.withLock { $0.waiters.count } }

    /// Lets every waiting read go on and holds nothing more.
    func release() {
        let waiters = state.withLock { state in
            state.held = []
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }

    /// Returns once a read of `name` may go on.
    func pass(_ name: String) async {
        await withCheckedContinuation { continuation in
            let goes = state.withLock { state in
                guard state.held.contains(name) else { return true }
                state.waiters.append(continuation)
                return false
            }
            if goes { continuation.resume() }
        }
    }
}

/// Text typed into agents' prompts.
final class SentText: Sendable {
    let items = Mutex<[String]>([])
    /// The pane each item went to.
    let panes = Mutex<[UUID]>([])
}

/// What tests read of the panel's changes and of the tab in front.
extension ReviewStore {
    /// The file of the panel's changes the tab in front shows, once it is read.
    var selection: ReviewSelection? {
        selectedPath.flatMap { changes?.selection(of: $0) }
    }

    /// Opens the first changed file in the preview tab, as a click on it does.
    func openFirstFile() {
        let first = changes?.shownFiles.first?.path ?? agentFiles.files.first?.path
        if let first { select(first) }
    }

    /// Waits for the panel's changes, then shows their first file unless one is shown.
    ///
    /// - Returns: True once the file is read.
    func showsFirstFile() async -> Bool {
        guard await eventually({ self.changes != nil && !self.isLoading }) else { return false }
        if selectedPath == nil { openFirstFile() }
        guard selectedPath != nil else { return false }
        return await eventually { self.selection != nil }
    }

    /// Whether blocks of the file in front roll back one at a time.
    var rollsBackBlocks: Bool {
        guard let changes, let selectedPath else { return false }
        return rollsBackBlocks(of: selectedPath, in: changes)
    }

    /// Why they do not roll back now.
    var blockRollbackRefusal: String? {
        guard let changes, let selectedPath else { return nil }
        return blockRollbackRefusal(of: selectedPath, in: changes)
    }

    func rollBack(_ blocks: [ChangeBlock]) async {
        guard let changes, let selectedPath else { return }
        await rollBack(blocks, of: selectedPath, in: changes)
    }
}

/// Notes on what the panel shows.
extension ReviewNotebook {
    private var panel: ReviewNotesPlace? { delegate?.notesPlace }

    @discardableResult
    func addNote(path: String, line: Int, onRemovedLine: Bool, code: String, text: String) -> LineNote? {
        panel.flatMap { addNote(path: path, line: line, onRemovedLine: onRemovedLine, code: code, text: text, at: $0) }
    }

    @discardableResult
    func addRangeNote(_ excerpt: DiffExcerpt, block: String, rowLine: Int, onRemovedLine: Bool, text: String)
        -> LineNote?
    {
        panel.flatMap {
            addRangeNote(excerpt, block: block, rowLine: rowLine, onRemovedLine: onRemovedLine, text: text, at: $0)
        }
    }

    func updateNote(_ id: UUID, text: String) {
        if let panel { updateNote(id, text: text, at: panel) }
    }

    @discardableResult
    func restoreNote(_ note: LineNote, text: String) -> LineNote? {
        panel.flatMap { restoreNote(note, text: text, at: $0) }
    }

    func notes(inFile path: String) -> [LineNote] {
        panel.map { notes(inFile: path, at: $0) } ?? []
    }

    func draft(inFile path: String) -> NoteDraft? {
        panel.flatMap { draft(inFile: path, at: $0) }
    }

    func keepDraft(_ draft: NoteDraft, inFile path: String) {
        if let panel { keepDraft(draft, inFile: path, at: panel) }
    }

    func discardDraft(inFile path: String) {
        if let panel { discardDraft(inFile: path, at: panel) }
    }

    @discardableResult
    func save(_ text: String, on line: NoteDraft.Place, inFile path: String, newFileLines: [String]?) -> Bool {
        guard let panel else { return false }
        return save(text, on: line, inFile: path, newFileLines: newFileLines, at: panel)
    }

    func settle(_ line: NoteDraft.Place, inFile path: String, in document: DiffDocument) -> NoteDraft.Place {
        panel.map { settle(line, inFile: path, in: document, at: $0) } ?? line
    }

    func outdatedNote(of line: NoteDraft.Place) -> LineNote? {
        panel.flatMap { outdatedNote(of: line, at: $0) }
    }
}
