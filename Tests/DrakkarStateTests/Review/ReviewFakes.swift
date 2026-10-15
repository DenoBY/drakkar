import DrakkarCore
import DrakkarServices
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
    /// Block rollbacks asked for, and how each ends.
    var blockRollbacks: [BlockRollbackRequest] = []
    var blockOutcome = BlockRollbackOutcome.rolledBack(staged: false)
    /// What claude does in the workspace while the merge runs: new untracked files and branch tips.
    var untrackedDuringMerge: [String] = []
    var headsDuringMerge: [String: String] = [:]
    /// Commits of the branch still outside main after the merge.
    var commitsAfterMerge: [Commit]?
    /// The branch `origin/HEAD` points to.
    var defaultBranch: String?
    /// What every commit count answers, and the revisions it was asked for.
    var ahead = 0
    var counted: [String] = []
    /// Targets of the diffs read, in order.
    var diffTargets: [DiffTarget] = []
    /// The pull request `gh` finds for every branch.
    var pullRequest: PullRequest?
}

/// A rollback git was asked for.
struct RollbackCall: Sendable {
    var paths: [String]
    var revision: String
    var deletingAdded: Bool
    var folder: URL
}

/// Git for Review tests: one project at `root` with workspaces in `.worktrees`.
final class ReviewGit: GitClient, Sendable {
    let state: Mutex<ReviewRepository>
    let root: URL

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
        let branch = isMain ? "main" : "worktree-\(repository.lastPathComponent)"
        let changes = state.uncommitted + state.untracked.map { FileChange(path: $0, kind: .untracked) }
        return StatusSnapshot(
            branch: branch,
            head: state.heads[repository.lastPathComponent] ?? "head-\(repository.lastPathComponent)",
            upstream: isMain ? "origin/main" : state.upstream,
            changes: changes
        )
    }

    func diff(_ target: DiffTarget, paths: [String], contextLines: Int, in repository: URL) async throws -> [FileDiff] {
        state.withLock {
            $0.diffTargets.append(target)
            return $0.diffs
        }
    }

    func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        state.withLock { $0.diffs }.map {
            let file = ReviewFile($0)
            return DiffStat(path: file.path, additions: file.additions, deletions: file.deletions)
        }
    }

    func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? { "base-\(first)" }

    func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        state.withLock {
            $0.counted.append(revisions)
            return $0.ahead
        }
    }

    func defaultBranch(remote: String, in repository: URL) async throws -> String? {
        state.withLock { $0.defaultBranch }
    }
    func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] { state.withLock { $0.commits } }
    func refs(in repository: URL) async throws -> [BranchRef] { state.withLock { $0.refs } }

    func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        Data("a\n<<<<<<< ours\nb\n=======\nc\n>>>>>>> theirs\n".utf8)
    }

    func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String { "c" }
    func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws {
        let call = RollbackCall(paths: paths, revision: revision, deletingAdded: deletingAdded, folder: repository)
        state.withLock { $0.rollbacks.append(call) }
    }

    func add(paths: [String], in repository: URL) async throws { state.withLock { $0.added += paths } }
    func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {}
    func checkout(_ branch: String, track: Bool, in repository: URL) async throws {}
    func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {}
    func fetch(in repository: URL) async throws {}
    func pull(_ mode: PullMode, in repository: URL) async throws {}
    func push(_ request: PushRequest, in repository: URL) async throws { state.withLock { $0.pushes.append(request) } }

    func remoteURL(name: String, in repository: URL) async throws -> String? {
        name == "origin" ? "git@github.com:o/r.git" : nil
    }

    func checkMerge(_ branch: String, into target: String, in repository: URL) async throws -> MergeTreeResult {
        MergeTreeResult(tree: "tree", conflictedPaths: [])
    }

    func merge(_ branch: String, strategy: MergeStrategy, in repository: URL) async throws -> MergeOutcome {
        state.withLock {
            $0.merges.append((branch, strategy))
            if case .merged = $0.mergeOutcome {
                $0.untracked += $0.untrackedDuringMerge
                $0.heads.merge($0.headsDuringMerge) { _, new in new }
                if let after = $0.commitsAfterMerge { $0.commits = after }
            }
            return $0.mergeOutcome
        }
    }

    func worktrees(in repository: URL) async throws -> [Worktree] { [] }
    func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {}
    func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws {}
    func unlockWorktree(at path: URL, in repository: URL) async throws {}
    func commonDir(in repository: URL) async throws -> URL { root.appending(path: ".git") }
    func renameBranch(_ name: String, to newName: String, in repository: URL) async throws {}
    func branchExists(_ name: String, in repository: URL) async throws -> Bool { false }
    func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool { false }
    func uniqueCommits(branch: String, in repository: URL) async throws -> Int { 0 }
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

    func nextFreeName(in project: URL, layout: WorktreeLayout) async throws -> String { "ws-9" }

    func setup(_ workspace: URL, in project: URL, preferences: ProjectPreferences) async -> SetupOutcome? { nil }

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
        let names = git.state.withLock { $0.workspaces }
        return [Workspace(name: "main", path: project, branch: "main", isMain: true)]
            + names.map {
                Workspace(
                    name: $0,
                    path: project.appending(path: ".worktrees/\($0)", directoryHint: .isDirectory),
                    branch: "worktree-\($0)",
                    isMain: false
                )
            }
    }

    func remove(plan steps: [RemovalStep], in project: URL, preferences: ProjectPreferences) async -> RemovalResult {
        var branch = BranchChoice.keep
        for case .deleteBranch(_, let force) in steps {
            branch = force ? .force : .ifMerged
        }
        git.state.withLock { state in
            for case .remove(let workspace, _) in steps {
                state.removed.append((workspace, branch))
                state.workspaces.removeAll { $0 == workspace.lastPathComponent }
            }
        }
        return RemovalResult(steps: steps.map { RemovalStepResult(step: $0, outcome: .done) })
    }
}

extension ReviewWorktrees: WorktreeInventory {
    func inventory(of repository: URL, legacyFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        let listed = try await workspaces(in: repository).map {
            Worktree(path: $0.path, head: "abc", branch: $0.branch)
        }
        let context = ClassifierContext(
            mainRoot: repository,
            legacyFolder: legacyFolder,
            drakkarRoot: drakkarRoot,
            home: repository
        )
        var entries = WorktreeClassifier.classify(entries: listed, gitdirFacts: [:], context: context)
        let state = git.state.withLock { $0 }
        let owner = AgentWorktreeOwner(agent: "claude", displayName: "Claude", isDisposable: true)
        for name in state.agentCopies {
            let path = repository.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
            entries.append(
                ClassifiedWorktree(
                    worktree: Worktree(path: path, head: "def", branch: "worktree-\(name)"),
                    kind: .agent(owner),
                    parent: repository
                )
            )
        }
        let nested = state.nestedInMain.isEmpty ? [:] : [repository: state.nestedInMain]
        return Inventory(entries: entries, nestedByCopy: nested)
    }
}

/// `gh` that is ready and opens pull request #7.
struct ReviewGitHub: GitHubClient {
    func availability(in repository: URL) async throws -> GitHubAvailability { .ready }

    func createPullRequest(_ draft: PullRequestDraft, in repository: URL) async throws -> PullRequest {
        PullRequest(
            number: 7,
            url: URL(string: "https://github.com/o/r/pull/7") ?? URL(filePath: "/"),
            title: draft.title,
            state: .open,
            isDraft: draft.isDraft,
            base: draft.base,
            head: draft.head
        )
    }

    /// The fake repository whose ``ReviewRepository/pullRequest`` every branch has.
    var git: ReviewGit?

    func pullRequest(forBranch branch: String, in repository: URL) async throws -> PullRequest? {
        git?.state.withLock { $0.pullRequest }
    }
}

/// A project on the Review fakes, with its review store.
@MainActor
struct ReviewHarness {
    let store: AppStore
    let git: ReviewGit
    let center: ReviewCenter
    let root: URL
    let appState: FakeAppState
    /// Text sent to agents, in order.
    let sent = SentText()

    /// Creates the fakes; the same `root` and `appState` let a second harness open what the first saved.
    init(_ repository: ReviewRepository = ReviewRepository(), root: URL? = nil, appState: FakeAppState? = nil) {
        self.root = root ?? URL(filePath: "/projects/\(UUID().uuidString)/project", directoryHint: .isDirectory)
        self.appState = appState ?? FakeAppState()
        let root = self.root
        let files = FakeFiles()
        files.add(root, .folder)
        git = ReviewGit(root: root, state: repository)
        let worktrees = ReviewWorktrees(git: git)
        store = AppStore(
            services: StoreServices(
                git: git,
                worktrees: worktrees,
                claudeLocator: FakeLocator(),
                hookServer: FakeHookServer(),
                sessions: FakeSessions(),
                settings: FakeSettings(),
                appState: self.appState,
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                files: files,
                writeHookSettings: { _ in URL(filePath: "/hooks.json") },
                environment: [:],
                inventory: worktrees
            )
        )
        let git = self.git
        center = ReviewCenter(
            services: ReviewServices(
                github: ReviewGitHub(git: git),
                trash: { url in git.state.withLock { $0.trashed.append(url) } },
                readFile: { _ in Data(git.state.withLock { $0.fileText }.utf8) },
                rollBackBlocks: { request in
                    git.state.withLock { state in
                        state.blockRollbacks.append(request)
                        return state.blockOutcome
                    }
                }
            )
        )
        let sent = self.sent
        center.sendToAgent = { _, pane, text in
            sent.items.withLock { $0.append(text) }
            sent.panes.withLock { $0.append(pane.id) }
            return true
        }
    }

    /// Opens the project and returns it with its review.
    func open() async -> (ProjectStore, ReviewStore) {
        await store.start(launchDirectory: nil)
        let project = await store.open(root)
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

/// Text typed into agents' prompts.
final class SentText: Sendable {
    let items = Mutex<[String]>([])
    /// The pane each item went to.
    let panes = Mutex<[UUID]>([])
}
