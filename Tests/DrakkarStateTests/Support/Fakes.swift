import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTestSupport
import Foundation
import Synchronization

/// How Claude Code runs flows, for the flow tests.
let flowDialect = ClaudeFlowDialect()

/// A repository the fake git describes.
struct FakeRepository: Sendable {
    var isGit = true
    var hasCommits = true
    /// The commit `status` reports as checked out.
    var head = "abc"
    /// The commit `status` reports in a folder, by folder name, where it is not `head`.
    var heads: [String: String] = [:]
    /// What `merge-base` answers.
    var mergeBase: String?
    /// The branch `status` and the worktree list report checked out; `nil` for a detached HEAD.
    var branch: String? = "main"
    var changes = 2
    /// Untracked paths `status` reports besides the `changes` modified files.
    var untracked: [String] = []
    /// Unmerged paths `status` reports after the modified files.
    var unmerged: [String] = []
    var workspaces: [String] = []
    /// Local branches `refs` reports.
    var branches: [String] = []
    /// What `log` returns, at most the query's limit after its skip.
    var commits: [Commit] = []
    /// The limits of the `log` queries, in order.
    var logLimits: [Int] = []
    /// Commits whose files `diff` was asked for, in order.
    var diffedCommits: [String] = []
    /// File contents at every revision, by path relative to the root.
    var blobs: [String: String] = [:]
    /// How many times `fileContents` ran.
    var blobReads = 0
    /// The merge or rebase stopped in the main checkout.
    var operation: GitOperation?
    /// What a Continue leaves in progress, such as the rebase stopped on its next commit.
    var operationAfterContinue: GitOperation?
    /// What a Skip leaves in progress.
    var operationAfterSkip: GitOperation?
    /// The sides of unmerged files in the index, by stage and then path.
    var stageBlobs: [Int: [String: String]] = [:]
    /// `abort`, `continue` and `skip`, in the order they ran.
    var operationCalls: [String] = []
    /// What `changesSinceStop` answers; `nil` fails as git would.
    var changesSinceStop: [String]? = []
    /// What a merge or rebase started in a folder stops on; `nil` when it goes through.
    var operationAfterStart: GitOperation?
    /// What each unmerged file's sides did, by path; both modified for a path not set.
    var unmergedFiles: [String: UnmergedFile] = [:]
    /// The contents `resolve` wrote, by path.
    var resolvedContents: [String: Data] = [:]
    /// The work tree's files as `workTreeContents` reads them, by path; `resolve` writes only over the bytes
    /// the caller read.
    var workTree: [String: Data] = [:]
    /// Why the next choice that resolves a conflict is refused; `nil` lets it through.
    var choiceFailure: GitError?
    /// What a choice that goes through comes to.
    var choiceOutcome = ConflictChoiceOutcome.resolved
    /// The URL of `origin` in a folder, by folder name; a folder not set has none.
    var origins: [String: String] = [:]
}

/// Git that answers from a ``FakeRepository``; workspaces live in `<root>/.worktrees`.
final class FakeGit: GitClient, Sendable {
    let repository: Mutex<FakeRepository>
    let root: URL
    /// The folders `status` and `numstat` ran in, in order.
    let statusRuns = Mutex<[URL]>([])
    let numstatRuns = Mutex<[URL]>([])
    /// Makes the repository check fail, as git does without an accepted Xcode license.
    let failsRepositoryCheck = Mutex(false)
    let folderDeletedAfterStatus = Mutex<String?>(nil)
    /// Makes `status` fail, as on a lock held by another process.
    let failsStatus = Mutex(false)
    /// Holds `deleteBranch` while closed, as a slow git would.
    let branchDeletion = Latch(isOpen: true)
    /// Holds `push` while closed, as a slow remote would.
    let pushes = Latch(isOpen: true)
    let slowRefs = FakeHold()

    init(root: URL, repository: FakeRepository = FakeRepository()) {
        self.root = root
        self.repository = Mutex(repository)
    }

    func repositoryRoot(containing folder: URL) async throws -> URL? {
        if failsRepositoryCheck.withLock({ $0 }) { throw CocoaError(.fileReadUnknown) }
        return repository.withLock { $0.isGit } ? root : nil
    }

    func initRepository(at folder: URL) async throws {
        repository.withLock {
            $0.isGit = true
            $0.hasCommits = false
        }
    }

    func hasCommits(in repository: URL) async throws -> Bool { self.repository.withLock { $0.hasCommits } }

    func remoteURL(name: String, in repository: URL) async throws -> String? {
        name == "origin" ? self.repository.withLock { $0.origins[repository.lastPathComponent] } : nil
    }
    func gitPath(_ path: String, in repository: URL) async throws -> URL { repository.appending(path: ".git/\(path)") }

    func status(in repository: URL) async throws -> StatusSnapshot {
        statusRuns.withLock { $0.append(repository) }
        if failsStatus.withLock({ $0 }) { throw CocoaError(.fileReadUnknown) }
        let state = self.repository.withLock { $0 }
        let changes =
            (0..<state.changes).map { FileChange(path: "f\($0)", kind: .modified) }
            + state.unmerged.map { FileChange(path: $0, kind: .conflicted) }
            + state.untracked.map { FileChange(path: $0, kind: .untracked) }
        return StatusSnapshot(
            branch: state.branch,
            head: state.hasCommits ? state.heads[repository.lastPathComponent] ?? state.head : nil,
            ahead: 1,
            changes: changes,
            unmerged: state.unmerged.map { UnmergedEntry(path: $0, code: "UU") }
        )
    }

    func diff(_ target: DiffTarget, paths: [String], contextLines: Int, in repository: URL) async throws -> [FileDiff] {
        if case .commit(let hash) = target { self.repository.withLock { $0.diffedCommits.append(hash) } }
        return []
    }

    func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        numstatRuns.withLock { $0.append(repository) }
        return [DiffStat(path: "f", additions: 5, deletions: 2)]
    }

    func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? {
        self.repository.withLock { $0.mergeBase }
    }
    func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        if folderDeletedAfterStatus.withLock({ $0 }) == repository.lastPathComponent {
            throw CocoaError(.fileNoSuchFile)
        }
        return 0
    }
    func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] {
        self.repository.withLock {
            $0.logLimits.append(query.limit)
            return Array($0.commits.dropFirst(query.skip).prefix(query.limit))
        }
    }
    func refs(in repository: URL) async throws -> [BranchRef] {
        await slowRefs.pass()
        return self.repository.withLock { $0.branches }.map {
            BranchRef(name: $0, fullName: "refs/heads/\($0)", kind: .local, target: "abc")
        }
    }
    func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        return self.repository.withLock {
            $0.blobReads += 1
            if case .stage(let stage) = revision { return $0.stageBlobs[stage]?[relative].map { Data($0.utf8) } }
            return $0.blobs[relative].map { Data($0.utf8) }
        }
    }

    func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String {
        self.repository.withLock { $0.hasCommits = true }
        return "def"
    }

    func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await fileContents(path, at: revision, in: repository)
    }

    func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws {}
    func add(paths: [String], in repository: URL) async throws {}
    func stage(_ contents: Data, at path: String, in repository: URL) async throws {}
    func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {}
    func checkout(_ branch: String, track: Bool, in repository: URL) async throws {}
    func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {
        await branchDeletion.wait()
        try Task.checkCancellation()
        self.repository.withLock { $0.branches.removeAll { $0 == name } }
    }
    func deleteBranch(_ name: String, at tip: String, in repository: URL) async throws {
        try await deleteBranch(name, force: true, in: repository)
    }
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
    func push(_ request: PushRequest, in repository: URL) async throws { await pushes.wait() }
    func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws {}

    func checkMerge(_ branch: String, into target: String, in repository: URL) async throws -> MergeTreeResult {
        MergeTreeResult(tree: nil, conflictedPaths: [])
    }
    func holdsPatches(_ target: String, of revision: String, in repository: URL) async throws -> Bool { false }

    func merge(
        _ branch: String,
        named name: String,
        strategy: MergeStrategy,
        uncommitted: MergeUncommitted,
        in repository: URL
    ) async throws -> MergeOutcome {
        .merged(head: "", uncommitted: .nothingToRestore)
    }

    func mergeStashReason(_ branch: String, in repository: URL) async throws -> MergeStashReason? { nil }

    func mergeWithoutCheckout(
        _ branch: String,
        into target: String,
        at tip: String,
        strategy: MergeStrategy,
        in repository: URL
    ) async throws -> MergeOutcome {
        .merged(head: "", uncommitted: .nothingToRestore)
    }

    func restoreUncommitted(_ stash: String, in repository: URL) async throws -> UncommittedRestore { .restored }

    func undoMerge(into branch: String, merged: String, previous: String, in repository: URL) async throws
        -> MergeUndo
    { .undone }

    func operationInProgress(in repository: URL, status: StatusSnapshot?) async throws -> GitOperation? {
        self.repository.withLock { $0.operation }
    }

    func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String] {
        guard let changes = self.repository.withLock({ $0.changesSinceStop }) else {
            throw GitError.commandFailed(command: "diff", status: 128, message: "fatal: unable to read index")
        }
        return changes
    }

    func abort(_ operation: GitOperation, in repository: URL) async throws {
        try self.repository.withLock { state throws(GitError) in
            state.operationCalls.append("abort")
            if let current = state.operation, !current.isSameStop(as: operation) {
                throw GitError.operationChanged(noun: operation.kind.noun)
            }
            state.operation = nil
        }
    }

    func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        try self.repository.withLock { state throws(GitError) in
            state.operationCalls.append("continue")
            if let current = state.operation, !current.isSameStop(as: operation) {
                throw GitError.operationChanged(noun: operation.kind.noun)
            }
            if let current = state.operation, current.hasConflicts {
                throw GitError.unresolvedConflicts(paths: current.conflictedPaths)
            }
            state.operation = state.operationAfterContinue
            return state.operation
        }
    }

    func skip(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        try self.repository.withLock { state throws(GitError) in
            state.operationCalls.append("skip")
            if let current = state.operation, !current.isSameStop(as: operation) || !current.canSkip {
                throw GitError.operationChanged(noun: operation.kind.noun)
            }
            state.operation = state.operationAfterSkip
            return state.operation
        }
    }

    func startMerge(_ target: String, in repository: URL) async throws -> OperationStart {
        try start("merge \(target)")
    }

    func startRebase(onto target: String, in repository: URL) async throws -> OperationStart {
        try start("rebase \(target)")
    }

    private func start(_ call: String) throws -> OperationStart {
        try repository.withLock { state throws(GitError) in
            state.operationCalls.append(call)
            if let current = state.operation {
                throw current.isMerge ? GitError.mergeInProgress : GitError.rebaseInProgress
            }
            state.operation = state.operationAfterStart
            return state.operation.map(OperationStart.stopped) ?? .finished
        }
    }

    func unmergedFiles(of operation: GitOperation, in repository: URL) async throws -> [UnmergedFile] {
        self.repository.withLock { state in
            (state.operation?.unmergedPaths ?? []).map {
                state.unmergedFiles[$0] ?? UnmergedFile(path: $0, branch: .modified, incoming: .modified)
            }
        }
    }

    func accept(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL) async throws {
        try resolving(paths, of: operation, call: "accept \(side) \(paths.joined(separator: ","))")
    }

    func conflictDetails(_ path: String, of operation: GitOperation, in repository: URL) async throws
        -> ConflictDetails?
    {
        operation.conflictKinds[path].map { kind in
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
    }

    func resolve(
        _ details: ConflictDetails,
        choosing choice: ConflictChoice,
        of operation: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome {
        let refusal = self.repository.withLock { state in
            defer { state.choiceFailure = nil }
            return state.choiceFailure
        }
        if let refusal {
            self.repository.withLock { $0.operationCalls.append("refused \(choice)") }
            throw refusal
        }
        try resolving(details.paths, of: operation, call: "choose \(choice) \(details.paths.joined(separator: ","))")
        return self.repository.withLock { $0.choiceOutcome }
    }

    func workTreeContents(_ path: String, in repository: URL) async -> Data? {
        self.repository.withLock { $0.workTree[path.hasPrefix("./") ? String(path.dropFirst(2)) : path] }
    }

    func resolve(
        _ path: String,
        with contents: Data,
        replacing onDisk: Data?,
        of operation: GitOperation,
        in repository: URL
    ) async throws {
        if self.repository.withLock({ $0.workTree[path] }) != onDisk { throw GitError.changedOnDisk(path: path) }
        try resolving([path], of: operation, call: "resolve \(path)")
        self.repository.withLock {
            $0.resolvedContents[path] = contents
            $0.workTree[path] = contents
        }
    }

    /// Takes `paths` out of the stop's unmerged ones, as resolving them does.
    private func resolving(_ paths: [String], of operation: GitOperation, call: String) throws {
        try repository.withLock { state throws(GitError) in
            state.operationCalls.append(call)
            guard var current = state.operation, current.isSameStop(as: operation) else {
                throw GitError.operationChanged(noun: operation.kind.noun)
            }
            current.unmergedPaths.removeAll(where: paths.contains)
            current.conflictedPaths.removeAll(where: paths.contains)
            current.terminalPaths.removeAll(where: paths.contains)
            state.operation = current
        }
    }

    func worktrees(in repository: URL) async throws -> [Worktree] { [] }
    func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {}
    func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws {}
    func removeWorktree(at path: URL, ifHeadIs head: String, in repository: URL) async throws {}
    func unlockWorktree(at path: URL, in repository: URL) async throws {}
    func repairWorktree(at path: URL, in repository: URL) async throws {}
    func commonDir(in repository: URL) async throws -> URL { repository.appending(path: ".git") }
    func renameBranch(_ name: String, to newName: String, in repository: URL) async throws {}
    func branchExists(_ name: String, in repository: URL) async throws -> Bool { false }
    func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool { false }
    func uniqueCommits(branches: [String], in repository: URL) async throws -> Int { 0 }
    func reflogTips(of name: String, in repository: URL) async throws -> [String] { [] }
}

/// Worktrees from the fake repository; `failNext` makes the next creation fail like git does.
final class FakeWorktrees: WorktreeManager, Sendable {
    let git: FakeGit
    let failNext = Mutex(false)
    /// The error the next creation throws instead of creating, as a failing hook makes git do.
    let nextError = Mutex<WorktreeError?>(nil)
    /// Makes listing the worktrees fail, as when git cannot run.
    let failList = Mutex(false)
    let createdOptions = Mutex<[WorkspaceOptions]>([])
    /// Runs once after the window's next read of the list and before the list is returned, to make it stale; this
    /// Mac's host's own reads, such as its count of the agents' workspaces, pass it by.
    let beforeList = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)
    /// The preferences each creation got.
    let createdPreferences = Mutex<[ProjectPreferences]>([])
    /// Copy progress reported while a workspace is created.
    let progressSteps = Mutex<[CopyProgress]>([])
    /// Runs after the progress was reported and before the creation returns.
    let duringCreate = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)
    /// How the setup ended in the next creation.
    let createSetup = Mutex<SetupOutcome?>(nil)
    /// The folders `setup` ran in, and what it answers.
    let setupRuns = Mutex<[URL]>([])
    let setupResult = Mutex<SetupOutcome?>(nil)
    /// Makes `setup` and the setup of each creation run this command until cancelled, then end as
    /// `.cancelled` with the output; `nil` for `setupResult` and `createSetup`.
    let setupRunsUntilStopped = Mutex<(command: String, output: String)?>(nil)
    /// The folders `fullSetup` ran in, and what it answers.
    let fullSetupRuns = Mutex<[URL]>([])
    let fullSetupResult = Mutex<SetupOutcome?>(nil)
    /// Makes `fullSetup` run until cancelled, then end as `.cancelled` with this output; `nil` for
    /// `fullSetupResult`.
    let fullSetupRunsUntilStopped = Mutex<String?>(nil)
    /// Makes `setup` and `fullSetup` refuse what the real manager refuses: no command, or one not approved.
    let checksApproval = Mutex(false)

    init(git: FakeGit) {
        self.git = git
    }

    func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout {
        WorktreeLayout(
            root: nil,
            repoKey: project.lastPathComponent,
            inRepositoryFolder: settings.inRepositoryWorktreesFolder
        )
    }

    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        let name = freeName(excluding: excluding)
        await slowName.pass()
        return name
    }

    /// A slow look for a free name: holds an answer already read.
    let slowName = FakeHold()

    func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        if let refusal = refusal(of: .setup, in: project, preferences: preferences) { return refusal.outcome }
        setupRuns.withLock { $0.append(workspace) }
        if let endless = setupRunsUntilStopped.withLock({ $0 }) { return await Self.runUntilStopped(endless.output) }
        return setupResult.withLock { $0 }
    }

    func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        if let refusal = refusal(of: .fullSetup, in: project, preferences: preferences) { return refusal.outcome }
        fullSetupRuns.withLock { $0.append(workspace) }
        if let output = fullSetupRunsUntilStopped.withLock({ $0 }) { return await Self.runUntilStopped(output) }
        return fullSetupResult.withLock { $0 }
    }

    /// What ``checksApproval`` refuses `command` with; `nil` when it runs.
    private func refusal(
        of command: PendingWorkspaceCommands.Command,
        in project: URL,
        preferences: ProjectPreferences
    ) -> (outcome: SetupOutcome?, Void)? {
        guard checksApproval.withLock({ $0 }) else { return nil }
        let settings = ProjectWorkspaceSettings.onDisk(project: project, preferences: preferences)
        guard let start = settings.start(command) else { return (nil, ()) }
        return start.approvalNeeded(by: preferences).map { ($0, ()) }
    }

    private static func runUntilStopped(_ output: String) async -> SetupOutcome {
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
        return .cancelled(output: output)
    }

    /// The first `ws-N` after the workspaces made so far that `excluding` does not hold.
    private func freeName(excluding: Set<String>) -> String {
        var number = git.repository.withLock { $0.workspaces.count } + 1
        while excluding.contains("ws-\(number)") { number += 1 }
        return "ws-\(number)"
    }

    func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {}

    let standIns = Mutex<[URL: AgentSeat]>([:])

    func setStandIn(_ standIn: AgentSeat?, of worktree: URL) async throws {
        standIns.withLock { $0[worktree] = standIn }
    }

    /// The worktrees each `assignPorts` call was asked about, in order.
    let portRuns = Mutex<[[URL]]>([])

    /// Gives the blocks from 41010 up, one per worktree asked, as for workspaces made before ports.
    func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        let earlier = portRuns.withLock { runs in
            defer { runs.append(worktrees) }
            return runs.joined().count
        }
        return Dictionary(
            uniqueKeysWithValues: worktrees.enumerated().map { index, worktree in
                (worktree, PortBlock(base: 41010 + 10 * (earlier + index), count: 10))
            }
        )
    }

    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws -> CreatedWorkspace {
        let reports = CreationReports(progress: progress)
        return try await create(options, in: project, layout: layout, preferences: preferences, reports: reports)
    }

    /// Adds the worktree, says so, then copies: `duringCreate` stands for the copy and the setup.
    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        reports: CreationReports
    ) async throws -> CreatedWorkspace {
        let name = options.name ?? "ws-1"
        if let error = nextError.withLock({ value in
            defer { value = nil }; return value
        }) {
            throw error
        }
        if failNext.withLock({ value in
            defer { value = false }; return value
        }) {
            throw WorktreeError.git(
                .commandFailed(
                    command: "worktree add",
                    status: 128,
                    message: "fatal: '\(name)' is already checked out at '…'"
                )
            )
        }
        createdOptions.withLock { $0.append(options) }
        createdPreferences.withLock { $0.append(preferences) }
        git.repository.withLock { $0.workspaces.append(name) }
        let made = workspace(name, in: project)
        removed.withLock { _ = $0.remove(made.path.standardizedFileURL) }
        // As this Mac's host's creation does, from the worktree's addition to the end of the creation.
        let notes = creationNotes.withLock { $0 }
        notes?.started(project, options, made)
        defer { notes?.ended(made.path) }
        reports.added?(made)
        for step in progressSteps.withLock({ $0 }) { reports.progress?(step) }
        if let hook = duringCreate.withLock({ $0 }) { await hook() }
        if let endless = setupRunsUntilStopped.withLock({ $0 }) {
            reports.setupStarted?(endless.command)
            let setup = await Self.runUntilStopped(endless.output)
            return created(workspace(name, in: project), setup)
        }
        return created(workspace(name, in: project), createSetup.withLock { $0 })
    }

    private func created(_ workspace: Workspace, _ setup: SetupOutcome?) -> CreatedWorkspace {
        var created = CreatedWorkspace(workspace: workspace, setup: setup)
        let isMachineUnreached = if case .couldNotStart = setup { true } else { false }
        guard !isMachineUnreached else { return created }
        created.setupRun = setup.map {
            WorkspaceCommandRun($0, command: "setup", started: Date(), duration: .zero)
        }
        return created
    }

    /// Who reads the list: the window runs ``beforeList``, this Mac's host does not.
    enum Reader {
        case window, host
    }

    func workspaces(in project: URL) async throws -> [Workspace] {
        try await workspaces(in: project, for: .window)
    }

    func workspaces(in project: URL, for reader: Reader) async throws -> [Workspace] {
        if failList.withLock({ $0 }) {
            throw WorktreeError.git(.commandFailed(command: "worktree list", status: 128, message: "fatal"))
        }
        let names = git.repository.withLock { $0.workspaces }
        if reader == .window {
            let hook = beforeList.withLock { hook in
                defer { hook = nil }
                return hook
            }
            if let hook { await hook() }
        }
        // A worktree outside the workspaces folder is not a workspace of the project.
        let elsewhere = Workspace(name: "other", path: URL(filePath: "/elsewhere/other/"), branch: "x", isMain: false)
        let branch = git.repository.withLock { $0.branch }
        return [Workspace(name: "main", path: project, branch: branch, isMain: true), elsewhere]
            + names.map { workspace($0, in: project) }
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
        for case .remove(let worktree, _, _) in steps {
            removed.withLock { _ = $0.insert(worktree.standardizedFileURL) }
        }
        return RemovalResult(steps: steps.map { RemovalStepResult(step: $0, outcome: .done) })
    }

    /// The worktrees a removal took away; the window drops them itself, this Mac's host no longer lists them.
    let removed = Mutex<Set<URL>>([])

    /// What this Mac's host is told of a creation: it started making a workspace of a project, and it ended.
    struct CreationNotes: Sendable {
        var started: @Sendable (_ project: URL, _ options: WorkspaceOptions, _ workspace: Workspace) -> Void
        var ended: @Sendable (_ folder: URL) -> Void
    }

    /// Tells this Mac's host of the creations, as its own creations tell it.
    let creationNotes = Mutex<CreationNotes?>(nil)

    private func workspace(_ name: String, in project: URL) -> Workspace {
        Workspace(
            name: name,
            path: project.appending(path: ".worktrees/\(name)", directoryHint: .isDirectory),
            branch: "worktree-\(name)",
            isMain: false,
            markerID: markerID.withLock { $0 }
        )
    }

    let markerID = Mutex<UUID?>(nil)
}

/// The inventory of the fake repository: its workspaces, classified like git's list would be, then
/// whatever a test adds.
final class FakeInventory: WorktreeInventory, Sendable {
    let worktrees: FakeWorktrees
    /// Worktrees listed after the workspaces, such as agents' copies.
    let extraEntries = Mutex<[ClassifiedWorktree]>([])
    /// Workspace names whose folder is gone: git still lists them, as prunable.
    let goneWorkspaces = Mutex<Set<String>>([])
    let nested = Mutex<[URL: [String]]>([:])
    let gitdirs = Mutex<[URL: URL]>([:])
    /// A slow `git worktree list`: holds a listing already read.
    let slowRead = FakeHold()
    /// What Forget drops.
    let entries: FakeEntryDropper

    init(worktrees: FakeWorktrees, entries: FakeEntryDropper = FakeEntryDropper()) {
        self.worktrees = worktrees
        self.entries = entries
    }

    func forgetEntry(gitdir: URL) async throws {
        try entries.drop(gitdir)
    }

    func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        try await inventory(
            of: repository,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot,
            for: .window
        )
    }

    func inventory(
        of repository: URL,
        inRepositoryFolder: String,
        drakkarRoot: URL?,
        for reader: FakeWorktrees.Reader
    ) async throws -> Inventory {
        let gone = goneWorkspaces.withLock { $0 }
        let listed = try await worktrees.workspaces(in: repository, for: reader).map { workspace in
            Worktree(
                path: workspace.path,
                head: "abc",
                branch: workspace.branch,
                prunableReason: gone.contains(workspace.path.lastPathComponent)
                    ? "gitdir file points to non-existent location" : nil
            )
        }
        let context = ClassifierContext(
            mainRoot: repository,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot,
            home: URL(filePath: "/home/", directoryHint: .isDirectory),
            agents: AgentDefinitions.known.registry
        )
        let entries = WorktreeClassifier.classify(entries: listed, gitdirFacts: [:], context: context)
        let inventory = Inventory(
            entries: entries + extraEntries.withLock { $0 },
            nestedByCopy: nested.withLock { $0 },
            gitdirs: gitdirs.withLock { $0 }
        )
        await slowRead.pass()
        return inventory
    }
}

/// The fake repository's inventory as this Mac's host lists it: each workspace a creation made carries the marker it
/// would have on the disk, with who made it and the agent that asked, which the host counts what holds its agents by.
final class MarkedInventory: WorktreeInventory, Sendable {
    let base: FakeInventory

    init(_ base: FakeInventory) {
        self.base = base
    }

    func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        var listed = try await base.inventory(
            of: repository,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot,
            for: .host
        )
        let removed = base.worktrees.removed.withLock { $0 }
        listed.entries.removeAll { removed.contains($0.worktree.path.standardizedFileURL) }
        let made = base.worktrees.createdOptions.withLock { $0 }
        let standIns = base.worktrees.standIns.withLock { $0 }
        for index in listed.entries.indices
        where [.workspace, .inRepositoryWorkspace].contains(listed.entries[index].kind) {
            let worktree = listed.entries[index].worktree
            let name = worktree.path.lastPathComponent
            guard let options = made.last(where: { ($0.name ?? "ws-1") == name }) else { continue }
            var marker = DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: repository.path(percentEncoded: false),
                name: name,
                branch: worktree.branch ?? name,
                base: options.base,
                task: options.task,
                createdBy: options.createdBy,
                sessionID: options.sessionID,
                paneID: options.paneID
            )
            marker.standIn =
                standIns.first { $0.key.standardizedFileURL == worktree.path.standardizedFileURL }?.value
            listed.entries[index].marker = marker
        }
        return listed
    }

    func workspaces(of project: URL, layout: WorktreeLayout) async throws -> Inventory {
        try await inventory(of: project, inRepositoryFolder: layout.inRepositoryFolder, drakkarRoot: layout.root)
    }

    func unfollow(_ project: URL) async {}

    func forgetEntry(gitdir: URL) async throws {
        try await base.forgetEntry(gitdir: gitdir)
    }
}

/// Holds the next call of a fake, after it has read its answer, until the test releases it.
final class FakeHold: Sendable {
    private enum State {
        case idle, armed
        case holding(Latch)
    }

    private let state = Mutex(State.idle)

    /// Makes the next call wait in ``pass()``.
    func holdNext() {
        state.withLock { $0 = .armed }
    }

    /// True while a call waits.
    var isHolding: Bool {
        state.withLock { state in
            guard case .holding = state else { return false }
            return true
        }
    }

    /// Lets the waiting call go on.
    func release() {
        let held = state.withLock { state -> Latch? in
            defer { state = .idle }
            guard case .holding(let latch) = state else { return nil }
            return latch
        }
        held?.open()
    }

    /// Waits until ``release()`` when this is the call ``holdNext()`` armed; returns at once otherwise.
    func pass() async {
        let held = state.withLock { state -> Latch? in
            guard case .armed = state else { return nil }
            let latch = Latch()
            state = .holding(latch)
            return latch
        }
        await held?.wait()
    }
}

/// Busy reasons by worktree path; every asked worktree gets an entry, as the real check gives.
final class FakeOccupancy: WorktreeOccupancy, Sendable {
    let reasons = Mutex<[URL: [BusyReason]]>([:])
    /// What Drakkar's own tabs keep busy, the answer to `.stoppedByQuit`.
    let drakkarWork = Mutex<[URL: [BusyReason]]>([:])
    /// The paths asked about, per call.
    let asked = Mutex<[[URL]]>([])
    /// The pids of the processes that exited; any other runs.
    let exited = Mutex<Set<Int32>>([])

    func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        let known = own == .stoppedByQuit ? drakkarWork.withLock { $0 } : reasons.withLock { $0 }
        asked.withLock { $0.append(worktrees.map(\.worktree.path)) }
        return Dictionary(uniqueKeysWithValues: worktrees.map { ($0.worktree.path, known[$0.worktree.path] ?? []) })
    }

    func runningProcesses(among pids: Set<Int32>) async -> Set<Int32> {
        pids.subtracting(exited.withLock { $0 })
    }
}

/// Takes the background commands in ``serving`` for listening on a port of their own, under any process; those
/// in ``working`` use a whole processor for a minute between two checks.
final class FakeServerProbe: ServerProbe, Sendable {
    /// The commands that listen.
    let serving = Mutex<Set<String>>([])
    /// The commands whose processes work.
    let working = Mutex<Set<String>>([])
    /// The pids asked about, one per check.
    let asked = Mutex<[Int32]>([])

    func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity] {
        let checks = asked.withLock {
            $0.append(pid)
            return $0.count
        }
        let serving = serving.withLock { $0 }
        let working = working.withLock { $0 }
        return commands.mapValues { command in
            ShellActivity(
                listens: serving.contains(command),
                processorTime: working.contains(command) ? .seconds(60 * checks) : .zero
            )
        }
    }
}

/// The arguments of made-up processes, by pid; an unknown pid reads as gone.
final class FakeCommandLines: ProcessCommandLines, Sendable {
    let arguments = Mutex<[Int32: [String]]>([:])
    /// The pids that are a terminal's own shell.
    let shells = Mutex<Set<Int32>>([])

    func arguments(of pid: Int32) -> [String]? {
        arguments.withLock { $0[pid] }
    }

    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
        .unreadable
    }

    func isSessionShell(_ pid: Int32) -> Bool {
        shells.withLock { $0.contains(pid) }
    }
}

/// Records the gitdirs of the worktree entries Forget drops; `failure` makes the next drop throw.
final class FakeEntryDropper: Sendable {
    let dropped = Mutex<[URL]>([])
    let failure = Mutex<WorktreeEntryError?>(nil)

    nonisolated func drop(_ gitdir: URL) throws {
        if let error = failure.withLock({ $0 }) { throw error }
        dropped.withLock { $0.append(gitdir) }
    }
}

final class FakeLocator: AgentLocator, Sendable {
    let lookupDescription = LoginShellAgentLocator.lookupDescription(of: "claude")
    let missing = Mutex(false)
    /// Runs before each answer, so a test can hold a start of claude in the middle.
    let pause = Mutex<(@Sendable () async -> Void)?>(nil)

    func locate(configuredPath: String?) async -> AgentLocation {
        if let pause = pause.withLock({ $0 }) { await pause() }
        // Like the real one, a path from Settings is the answer, found or not.
        guard missing.withLock({ $0 }) else { return .found(URL(filePath: configuredPath ?? "/bin/claude")) }
        return .notFound(configuredPath: configuredPath)
    }

    func forget() async {}
}

struct FakeHookServer: HookServer {

    func start() async throws(HookServerError) -> HookEndpoint {
        HookEndpoint(url: URL(filePath: "/hook"), token: "t")
    }

    func stop() async {}
    func provideMCPTools(_ handler: any MCPToolHandler) async {}
}

final class FakeSessions: SessionStore, Sendable {
    /// What the registry lists.
    let live = Mutex<[AgentPresence]>([])

    /// What every list of sessions gives.
    let summaries = Mutex<[SessionSummary]>([])

    /// Gates that hold a list of sessions of their folder until the test opens them.
    let heldFolders = Mutex<[URL: Latch]>([:])

    func sessions(in scope: SessionScope) async -> [SessionSummary] {
        let gate = heldFolders.withLock { held in scope.directories.compactMap { held[$0] }.first }
        await gate?.wait()
        return summaries.withLock { $0 }
    }
    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        let current = summaries.withLock { $0 }
        return AsyncStream { continuation in
            continuation.yield(current)
            listeners.withLock { $0.append(continuation) }
        }
    }

    private let listeners = Mutex<[AsyncStream<[SessionSummary]>.Continuation]>([])

    /// Lists `list` from now on and sends it to the streams open now, as a change on disk would.
    func publish(_ list: [SessionSummary]) {
        summaries.withLock { $0 = list }
        for listener in listeners.withLock({ $0 }) { listener.yield(list) }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] { [] }
    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        AsyncThrowingStream { _ in }
    }
    /// How many times the registry was read.
    let liveReads = Mutex(0)

    func liveSessions() async -> [AgentPresence] {
        liveReads.withLock { $0 += 1 }
        return live.withLock { $0 }
    }
    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> { AsyncStream { _ in } }
    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {}

    /// Sessions whose transcript is nowhere; every other one has one.
    let lostTranscripts = Mutex<Set<String>>([])
    /// True while whether a transcript is there cannot be told, as without a connection.
    let transcriptsUnknown = Mutex(false)

    func hasTranscript(ofSession sessionID: String) async -> Bool? {
        guard !transcriptsUnknown.withLock({ $0 }) else { return nil }
        return !lostTranscripts.withLock { $0.contains(sessionID) }
    }

    /// What each session's transcript calls it, by session.
    let titles = Mutex<[String: SessionTitle]>([:])
    /// The sessions whose titles were read, in order.
    let titleReads = Mutex<[String]>([])

    func title(of session: AgentSession, in directory: URL) async -> SessionTitle? {
        titleReads.withLock { $0.append(session.id) }
        return titles.withLock { $0[session.id] }
    }
}

final class FakeSettings: SettingsStore, Sendable {
    let current = Mutex(Settings())
    private let listeners = Mutex<[AsyncStream<Settings>.Continuation]>([])

    func load() async -> Settings { current.withLock { $0 } }
    func save(_ settings: Settings) async throws(PersistenceError) { current.withLock { $0 = settings } }

    /// Changes only ``echo(_:)`` gives: a save does not come back by itself.
    func changes() async -> AsyncStream<Settings> {
        let (stream, continuation) = AsyncStream.makeStream(of: Settings.self)
        listeners.withLock { $0.append(continuation) }
        return stream
    }

    /// Gives every listener `settings`, as the settings file's change after a save comes back.
    func echo(_ settings: Settings) {
        for listener in listeners.withLock({ $0 }) { listener.yield(settings) }
    }
}

final class FakeAppState: AppStateStore, Sendable {
    let saved = Mutex<AppState?>(nil)
    /// Holds the next save until ``releaseHeldSave()``, as a slow disk would.
    let holdsNextSave = Mutex(false)
    private let held = Mutex<CheckedContinuation<Void, Never>?>(nil)

    var isHoldingSave: Bool { held.withLock { $0 != nil } }

    func load() async throws(PersistenceError) -> AppState? { saved.withLock { $0 } }

    func save(_ state: AppState) async throws(PersistenceError) {
        let holds = holdsNextSave.withLock { holds in
            defer { holds = false }
            return holds
        }
        if holds {
            await withCheckedContinuation { continuation in held.withLock { $0 = continuation } }
        }
        saved.withLock { $0 = state }
    }

    func releaseHeldSave() {
        held.withLock { continuation in
            continuation?.resume()
            continuation = nil
        }
    }
}

/// The projects' preferences as a host keeps them: each change laid over its entry.
final class FakePreferences: ProjectPreferencesStorage {
    let entries = Mutex<[ProjectPreferences]>([])
    /// True while changes wait for ``flush()``, as the host's storage sends them a moment later.
    let holdsUntilFlush = Mutex(false)
    private let held = Mutex<[(entry: ProjectPreferences, previous: ProjectPreferences)]>([])

    func load() async -> [ProjectPreferences]? { entries.withLock { $0 } }

    func keep(_ entry: ProjectPreferences, previous: ProjectPreferences) {
        if holdsUntilFlush.withLock({ $0 }) {
            held.withLock { $0.append((entry, previous)) }
        } else {
            apply(entry, previous: previous)
        }
    }

    func flush() async {
        let waiting = held.withLock { held in
            defer { held = [] }
            return held
        }
        for change in waiting { apply(change.entry, previous: change.previous) }
    }

    private func apply(_ entry: ProjectPreferences, previous: ProjectPreferences) {
        guard let change = try? ProjectPreferencesChange(from: previous, to: entry) else { return }
        entries.withLock { entries in
            if let changed = try? change.applied(to: entries) { entries = changed }
        }
    }

    /// The first entry kept.
    var first: ProjectPreferences? { entries.withLock { $0.first } }

    /// The entry kept for the project at `root`.
    func entry(of root: URL) -> ProjectPreferences? {
        let path = root.path(percentEncoded: false)
        return entries.withLock { $0.last { $0.root.path(percentEncoded: false) == path } }
    }
}

final class FakeNotifier: Notifier, Sendable {
    let posted = Mutex<[BannerNotification]>([])
    /// The tabs whose notifications were cleared, in order.
    let cleared = Mutex<[String]>([])
    /// What macOS answers about the permission; System Settings may change it at any time.
    let permissionNow = Mutex<NotificationPermission>(.allowed)

    var activations: AsyncStream<BannerNotification.Activation> { AsyncStream { _ in } }
    func requestAuthorization() async -> Bool { permissionNow.withLock { $0 == .allowed } }
    func permission() async -> NotificationPermission { permissionNow.withLock { $0 } }
    func post(_ notification: BannerNotification) async { posted.withLock { $0.append(notification) } }
    func clear(tabID: String) async { cleared.withLock { $0.append(tabID) } }
    func refreshPending() async {}
    func pendingCounts() async -> AsyncStream<Int> { AsyncStream { _ in } }
}

extension AppStore {
    /// Closes every notice in the windows' stacks, as × does.
    func closeAllNotices() {
        for notice in noticeCenter.stacks.values.joined() { noticeCenter.dismiss(notice.id, reason: .closed) }
    }
}

extension BannerNotification {
    /// The agent state a banner tells: in these categories only agent states post banners.
    var kind: AgentStateNotice.Kind? {
        switch category {
        case .needsYou: body.hasPrefix("Usage limit") ? .limit : .needsYou
        case .finished: body.hasPrefix("Failed") ? .failed : .finished
        default: nil
        }
    }
}

/// Workspace file tools that find `entries` not copied and fill no agent's copy.
struct FakeWorkspaceFiles: WorkspaceFileTools {
    var entries: [NotCopiedEntry] = []

    func ignoredPaths(_ paths: [String], in project: URL) async -> Set<String> { [] }

    func visibleToGit(_ paths: [String], in project: URL) async -> Set<String> { [] }

    func visibleCopyPaths(_ lines: [String], in project: URL) async -> [String: [String]]? { [:] }

    func trackedPaths(_ paths: [String], in project: URL) async -> Set<String>? { [] }

    func ignoreOnThisMac(_ path: String, in checkout: URL) async throws {}

    func notCopied(in project: URL, copy: [String]) async -> [NotCopiedEntry] { entries }

    func drakkarFolder(in project: URL) async -> DrakkarFolderFiles { DrakkarFolderFiles() }
}

/// Files and folders that exist, by normalized path.
final class FakeFiles: FileProbe, Sendable {
    private let known = Mutex<[String: FileKind]>([:])
    /// Runs before each answer, with the path asked about: what changes there changes while the caller waits.
    let beforeAnswer = Mutex<(@Sendable (URL) async -> Void)?>(nil)
    let unknown = Mutex<Set<String>>([])

    func add(_ url: URL, _ kind: FileKind) {
        known.withLock { $0[url.standardizedFileURL.path(percentEncoded: false)] = kind }
    }

    func kind(of url: URL) async throws(FileProbeError) -> FileKind? {
        if let hook = beforeAnswer.withLock({ $0 }) { await hook(url) }
        if unknown.withLock({ $0.contains(PathKey.normalized(url)) }) { throw .unknown }
        return known.withLock { $0[url.standardizedFileURL.path(percentEncoded: false)] }
    }

    /// A slow look for nested repositories: holds an answer already read.
    let slowNested = FakeHold()

    /// Reads the disk, which the made-up folders leave alone: they hold nothing.
    func nestedRepositories(in folder: URL) async -> [URL] {
        let nested = HostFileProbe.byName(NestedRepositories.firstLevel(in: folder))
        await slowNested.pass()
        return nested
    }
}

struct FakeWatcher: FileWatcher {
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> { AsyncStream { _ in } }

    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        AsyncThrowingStream { _ in }
    }
}

/// An app store on fakes, with a project folder that exists on disk.
@MainActor
struct Harness {
    let store: AppStore
    let git: FakeGit
    let worktrees: FakeWorktrees
    let inventory: FakeInventory
    let occupancy = FakeOccupancy()
    let commandLines = FakeCommandLines()
    let serverProbe = FakeServerProbe()
    /// Hands hooks to this Mac's in-process host, as the app's hook server does.
    let hooks = EngineHookRelay()
    let entries = FakeEntryDropper()
    let locator = FakeLocator()
    let notifier = FakeNotifier()
    let appState = FakeAppState()
    let preferences = FakePreferences()
    let settings = FakeSettings()
    let files = FakeFiles()
    /// This Mac's hold off sleep, which this Mac's host takes while the agents work and the settings let it.
    let sleepHold = FakeSleepHold()
    /// The hold of the switch that keeps the screen on.
    let screenHold = FakeSleepHold()
    let sessions = FakeSessions()
    /// The agents' session registry this Mac's host follows.
    let registry = FakeRegistry()
    /// The time of the store and of this Mac's host: the real one until a test sets it.
    let clock = TaskClock()
    /// The instant this Mac's host checks shells for servers by: the real one until a test sets it.
    let probeClock = ProbeClock()
    let userInput = FakeUserInput()
    /// This Mac's host, which other clients can connect to too.
    let thisMac: LocalHost
    let root: URL

    /// - Parameters:
    ///   - repository: What the fake git describes.
    ///   - agent: The agent the store and this Mac's host run, besides Claude Code.
    ///   - root: A real folder to open instead of a made-up one.
    ///   - client: Git to use instead of the fake, such as the real one on `root`.
    ///   - flowStore: The flows; none by default.
    ///   - flowPlugins: The flow plugins this Mac's host builds; none by default, so claude gets no `--plugin-dir`.
    ///   - hostPreferences: Keeps the projects' preferences on this Mac's host, as the app does, in place of
    ///     ``preferences``: the host then reads them, such as the flow each project follows.
    ///   - hostRunLog: Keeps the workspaces' last runs on this Mac's host, as the app does, in place of memory: the
    ///     host then reads them, such as for `workspace_settings`.
    ///   - fileWatcher: Follows the disk; nothing ever changes by default.
    ///   - hookServer: Takes the agents' hooks; one that never loses its port by default.
    ///   - writeHookSettings: Writes the hook files for an endpoint; writes nothing by default.
    ///   - writeFakeHooks: The same for the tests' own agent.
    ///   - workspaceFiles: Tells what new workspaces miss; git on the disk by default.
    ///   - asksFirstWorkspaceSetup: Whether the first New workspace asks "Set up workspaces for …?".
    ///   - probe: Finds servers among background shells instead of ``serverProbe``, such as the real one.
    ///   - backlog: Keeps the backlogs; none by default, so they live only in memory.
    ///   - supportFolder: Drakkar's data folder; none by default.
    ///   - automations: Automations, connections and the Inbox; none by default.
    ///   - terminals: The terminals of this Mac's host; the surface runs the program itself by default.
    ///   - turns: How long this Mac's host waits, and how often it checks, for the agents' turns; its wake grace is
    ///     the store's for the reports of workspaces too. Its clocks are ``clock`` and ``probeClock``.
    ///   - transport: Stands between the store and this Mac's host on each connection; `nil` leaves them together.
    ///   - workspaceSettings: Reads and writes the projects' workspace settings; the disk by default.
    ///   - servers: What the stores of servers' places are built over; none by default, so no place opens.
    ///   - connectionsSource: What the servers that sync connections get; none by default, so nothing syncs.
    ///   - agentProxy: What the proxy of the agents takes; none by default, so the store has no proxy.
    ///   - ask: What answers questions about the code on this Mac's host; nothing by default.
    ///   - hostAutomations: The automations this Mac's host answers its agents' automation tools about, as the app's
    ///     does; none by default.
    ///   - connectionBook: This Mac's connections, which its host reads and changes for the window and the agents, as
    ///     the app's does; none by default.
    ///   - hostWatchesFolders: Whether this Mac's host follows folders with FSEvents. Off for a host that watches its
    ///     data folder from the start: the host outlives its test, and each watch holds a folder and its parents open.
    ///   - power: What powers this Mac; by default it does not tell.
    init(
        repository: FakeRepository = FakeRepository(),
        agent: AgentUnderTest = .claude,
        root: URL? = nil,
        client: (any GitClient)? = nil,
        flowStore: (any FlowStore)? = nil,
        flowPlugins: TestFlowPlugins? = nil,
        hostPreferences: Bool = false,
        hostRunLog: Bool = false,
        fileWatcher: any FileWatcher = FakeWatcher(),
        hookServer: any HookServer = FakeHookServer(),
        writeHookSettings: @escaping @Sendable (HookEndpoint) throws -> ClaudeLaunchFiles = { _ in
            ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json"))
        },
        writeFakeHooks: @escaping @Sendable (HookEndpoint) throws -> Void = { _ in },
        workspaceFiles: (any WorkspaceFileTools)? = nil,
        asksFirstWorkspaceSetup: Bool = false,
        probe: (any ServerProbe)? = nil,
        backlog: (any BacklogStorage)? = nil,
        supportFolder: URL? = nil,
        automations: AutomationServices? = nil,
        terminals: (any HostTerminals)? = nil,
        turns: AgentTurnTimings = .harness(),
        transport: (@Sendable (any HostTransport) -> any HostTransport)? = nil,
        workspaceSettings: any WorkspaceSettingsStore = WorkspaceSettingsDisk(log: DrakkarLog.silent),
        servers: ServerParts? = nil,
        connectionsSource: (any ConnectionsSourceReading)? = nil,
        agentProxy: AgentProxyServices? = nil,
        ask: AskParts = .unanswered,
        hostAutomations: AutomationRunnerParts = .idle(),
        connectionBook: (any ConnectionsBook & ConnectionsBookEdits)? = nil,
        hostWatchesFolders: Bool = true,
        power: (any PowerSource)? = nil
    ) {
        var turns = turns
        let clock = clock
        let probeClock = probeClock
        turns.now = { clock.date }
        turns.instant = { probeClock.now }
        let registry = registry
        self.root = root ?? URL(filePath: "/projects/\(UUID().uuidString)/project", directoryHint: .isDirectory)
        files.add(self.root, .folder)
        git = FakeGit(root: self.root, repository: repository)
        worktrees = FakeWorktrees(git: git)
        inventory = FakeInventory(worktrees: worktrees, entries: entries)
        let notes = hooks.creationNotes()
        worktrees.creationNotes.withLock { $0 = notes }
        let host = LocalHost.inProcess(
            hooks: hooks,
            agent: agent,
            terminals: terminals,
            turnTimings: turns,
            serverProbe: probe ?? serverProbe,
            liveSessions: { registry.updates() },
            // The host's lists are the fake repository's too, with the markers its creations wrote.
            listInventory: MarkedInventory(inventory),
            watchesFolders: hostWatchesFolders,
            flowPlugins: flowPlugins,
            automations: hostAutomations,
            ask: ask,
            connectionBook: connectionBook,
            sleepHold: sleepHold,
            power: power
        )
        thisMac =
            transport.map { wrap in
                LocalHost(hostId: host.hostId, build: host.build) { wrap(await host.connect()) }
            } ?? host
        let files = files
        var services = StoreServices(
            git: MachineGit(
                git: client ?? git,
                workspaceSettings: workspaceSettings,
                // Real git: the fake one sees no files, and these tools read what git sees on the disk.
                workspaceFiles: workspaceFiles
                    ?? LocalWorkspaceFileTools(
                        git: CLIGitClient(runner: SystemProcessRunner()),
                        settings: WorkspaceSettingsDisk(
                            log: DrakkarLog.silent,
                            git: CLIGitClient(runner: SystemProcessRunner())
                        )
                    )
            ),
            worktrees: worktrees,
            adapters: AgentAdapterSet(
                [ClaudeAdapter(locator: locator, writeHookFiles: { endpoint, _ in try writeHookSettings(endpoint) })]
                    + agent.ownMacAdapters(writeFiles: writeFakeHooks)
            ),
            hookServer: hookServer,
            sessions: sessions,
            settings: settings,
            appState: appState,
            notifier: notifier,
            fileWatcher: fileWatcher,
            folderWatcher: fileWatcher,
            files: files,
            agentFiles: AgentFilesSync.onThisMac,
            environment: [:],
            shellIntegration: ShellIntegration(folder: AppSupportFolder(url: URL(filePath: "/support/"))),
            inventory: inventory,
            occupancy: occupancy,
            flowStore: flowStore,
            flowPlugins: flowPlugins,
            backlog: backlog,
            preferences: hostPreferences
                ? HostProjectPreferences(client: thisMac.client, delay: .zero) : preferences,
            commandLines: commandLines,
            leftBehind: MachineProcesses.onThisMac(),
            asksFirstWorkspaceSetup: asksFirstWorkspaceSetup,
            workspaceRuns: hostRunLog
                ? HostWorkspaceRunLog(client: thisMac.client, failed: { _, _ in }) : WorkspaceRunCache(send: nil),
            supportFolder: supportFolder,
            createFolder: { files.add($0, .folder) },
            automations: automations
        )
        services.serverParts = servers?.parts
        services.serverTerminals = servers?.terminals
        services.machineCache = servers?.cache
        services.connectionsSource = connectionsSource
        services.agentProxy = agentProxy
        store = AppStore(
            services: services,
            thisMac: thisMac,
            screenHold: screenHold,
            sinceLastInput: { [userInput] in userInput.sinceLast },
            nextInput: { [userInput] in await userInput.next.wait() },
            commandShortcut: { _, _ in nil }
        )
        store.playHooks(into: hooks)
        store.now = { clock.date }
        // The tests tick the automations by hand and count what a tick does: under load a test outlasts the
        // minute after which the store would tick by itself.
        store.automations.tickEvery = nil
        // Notices stay until a test dismisses or expires them: under load a test outlasts the seconds a notice
        // stands on its own, and finds it gone to the history. A test of their time sets a clock it moves by hand.
        store.noticeCenter.clock = NoticeClock(
            now: { ContinuousClock.now },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    /// Starts the store and opens the project folder, which this Mac's host lists from the fake repository.
    func open() async -> ProjectStore {
        let layout = try? await worktrees.layout(for: root, settings: Settings())
        if let layout, let engine = hooks.engine.withLock({ $0 }) { await engine.layOut(root, as: layout) }
        await store.start(launchDirectory: nil)
        return await store.opened(root)
    }

    /// Shows Scratch and returns its pane's id, which its agent calls Drakkar's tools with.
    func scratchAgent() async -> String? {
        store.scratch.show()
        _ = await eventually { store.scratch.activeTab?.pane != nil }
        return store.scratch.activeTab?.pane?.agentID
    }

    /// Lists `live` in the agents' session registry and waits until this Mac's host read it.
    ///
    /// - Returns: False when the host did not read it, as one that knows no agent's turn yet does not follow the
    ///   registry.
    func list(_ live: [AgentPresence]) async -> Bool {
        // As the registry of a real agent tells of what its hooks told before: the host takes them first.
        guard await eventually({ !store.holdsPlayedHooks }) else { return false }
        await hooks.engine.withLock { $0 }?.waitForQueued()
        let listed = registry.list(live)
        return await eventually { registry.read >= listed }
    }

    /// Waits until this Mac's host took every hook played before, and the window took the notices it posted of them.
    func noticesTold() async {
        _ = await eventually { !store.holdsPlayedHooks }
        await hooks.engine.withLock { $0 }?.waitForQueued()
        await store.appNotices.hostNotices.caughtUp()
    }

    /// The turn of the agent in `pane` as this Mac's host follows it.
    func hostTurn(of pane: PaneModel) async -> AgentTurn? {
        await hooks.engine.withLock { $0 }?.turn(ofAgent: pane.agentID)
    }
}

extension AgentTurnTimings {
    /// The timings of a harness: a shell serves as soon as it is found to listen, unless the test waits for that
    /// with `settle`.
    static func harness(
        wakeGrace: Duration? = nil,
        promptGrace: Duration? = nil,
        probeInterval: Duration = .seconds(3),
        bindWindow: Duration = .seconds(60),
        settle: Duration = .zero,
        checkInterval: Duration = .seconds(60)
    ) -> AgentTurnTimings {
        var timings = AgentTurnTimings(wakeGrace: wakeGrace, promptGrace: promptGrace)
        timings.serverProbeInterval = probeInterval
        timings.serverBindWindow = bindWindow
        timings.serverSettle = settle
        timings.checkInterval = checkInterval
        return timings
    }
}

/// The time the store and this Mac's host go by: the real one until a test sets it, which it moves on from there.
nonisolated final class TaskClock: Sendable {
    private let pinned = Mutex<Date?>(nil)

    var date: Date {
        get { pinned.withLock { $0 } ?? Date() }
        set { pinned.withLock { $0 = newValue } }
    }

    /// Stops the clock at the real time, for the test to move on.
    @discardableResult
    func stop() -> TaskClock {
        date = Date()
        return self
    }
}

/// The agents' session registry as this Mac's host follows it: each list a test makes is told once, and the test
/// sees when the host read it.
nonisolated final class FakeRegistry: Sendable {
    private struct State {
        var listed: [AgentPresence] = []
        /// How many lists were made.
        var made = 0
        /// The last list the host took whole: it asks for the next one once it did.
        var read = 0
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    /// The number of the last list the host read.
    var read: Int { state.withLock { $0.read } }

    /// Lists `live`.
    ///
    /// - Returns: Its number, for ``read``.
    func list(_ live: [AgentPresence]) -> Int {
        let (made, waiting) = state.withLock { state in
            state.listed = live
            state.made += 1
            defer { state.waiting = [:] }
            return (state.made, state.waiting.values)
        }
        for waiter in waiting { waiter.resume() }
        return made
    }

    /// The lists as they are made, from the last one made before.
    func updates() -> AsyncStream<[AgentPresence]> {
        let given = Mutex(0)
        return AsyncStream(unfolding: { [self] in
            let last = given.withLock { $0 }
            // Asked again: the last list is taken whole.
            state.withLock { $0.read = max($0.read, last) }
            while !Task.isCancelled {
                if let next = state.withLock({ $0.made > last ? ($0.made, $0.listed) : nil }) {
                    given.withLock { $0 = next.0 }
                    return next.1
                }
                await waitForList(after: last)
            }
            return nil
        })
    }

    private func waitForList(after last: Int) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let made = state.withLock { state in
                    if state.made > last || Task.isCancelled { return true }
                    state.waiting[id] = waiter
                    return false
                }
                if made { waiter.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
        }
    }
}

extension WorkspaceSettingsState {
    /// Done in a Workspace settings card that read the settings just now.
    @discardableResult
    func saveWorkspaceSettings(setup: String?, teardown: String?, copy: [String]) -> Bool {
        saveWorkspaceSettings(setup: setup, teardown: teardown, copy: copy, shown: snapshot())
    }
}

/// What a harness builds the stores of servers' places over.
struct ServerParts {
    var parts: @MainActor @Sendable (ServerPlace) -> MachineParts
    var terminals: (any ServerTerminals)?
    var cache: (any MachineCacheStoring)?
}
