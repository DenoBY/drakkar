import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review compare switch")
struct ReviewCompareTests {
    private func find(
        branch: String?,
        isMain: Bool = false,
        defaultBranch: String? = "main",
        mainBranch: String? = "develop",
        branches: Set<String> = ["main", "develop", "release", "origin/main"]
    ) -> ReviewBase? {
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: isMain,
            defaultBranch: defaultBranch,
            mainBranch: mainBranch,
            branches: branches
        )
        return lookup.base(remote: "origin")
    }

    // MARK: - Finding the base

    @Test("A workspace takes the branch Merge goes into, then the default branch")
    func workspaceOrder() {
        #expect(find(branch: "worktree-fix") == ReviewBase(name: "develop", source: .mainCheckout))
        #expect(find(branch: "worktree-fix", mainBranch: nil) == ReviewBase(name: "main", source: .defaultBranch))
    }

    @Test("Your branch takes the default branch, then the main checkout's")
    func mainOrder() {
        #expect(find(branch: "feature", isMain: true) == ReviewBase(name: "main", source: .defaultBranch))
        #expect(
            find(branch: "feature", isMain: true, defaultBranch: nil)
                == ReviewBase(name: "develop", source: .mainCheckout)
        )
    }

    @Test("On the default branch itself the base is its copy on origin; without one there is none")
    func ownRemote() {
        #expect(find(branch: "main", isMain: true) == ReviewBase(name: "origin/main", source: .notPushed))
        #expect(find(branch: "main", isMain: true, branches: ["main"]) == nil)
        #expect(
            find(branch: "main", isMain: true, defaultBranch: nil, mainBranch: "main")
                == ReviewBase(name: "origin/main", source: .notPushed)
        )
    }

    @Test("Without origin/HEAD, your branch on master beside main shows what master has not pushed")
    func guessedDefaultOnConventionalBranch() {
        func onMain(_ branch: String, guessed: Bool) -> ReviewBase? {
            ReviewBaseLookup(
                branch: branch,
                isMain: true,
                defaultBranch: "main",
                defaultBranchIsGuessed: guessed,
                mainBranch: branch,
                branches: ["master", "origin/main", "origin/master", "origin/develop"]
            ).base(remote: "origin")
        }
        #expect(onMain("master", guessed: true) == ReviewBase(name: "origin/master", source: .notPushed))
        // origin/HEAD names main: master compares with it as before.
        #expect(onMain("master", guessed: false) == ReviewBase(name: "origin/main", source: .defaultBranch))
        // Another branch still takes the guess, main before master.
        #expect(onMain("feature", guessed: true) == ReviewBase(name: "origin/main", source: .defaultBranch))
    }

    @Test("A base only on origin is taken as origin's; a missing one is skipped")
    func remoteOnly() {
        #expect(
            find(branch: "feature", isMain: true, branches: ["origin/main"])
                == ReviewBase(name: "origin/main", source: .defaultBranch)
        )
        #expect(
            find(branch: "feature", isMain: true, defaultBranch: "gone")
                == ReviewBase(name: "develop", source: .mainCheckout)
        )
    }

    @Test("An agent's copy takes its parent's branch, or the parent's HEAD when detached")
    func agentParentBase() {
        let parent = ReviewBaseLookup.Parent(name: "ws-1", ref: "feature")
        let base = ReviewBaseLookup(
            branch: "worktree-agent-a1",
            isMain: false,
            parent: parent,
            defaultBranch: "main",
            mainBranch: "develop",
            branches: ["main", "develop", "release"]
        ).base(remote: "origin")
        #expect(base == ReviewBase(name: "feature", source: .parentWorkspace, label: "vs ws-1 (parent)"))
        #expect(base?.note == "parent")
        let detached = ReviewBaseLookup.Parent(name: "main", ref: "9f3c2ab")
        let fromHead = ReviewBaseLookup(
            branch: "worktree-agent-a1",
            isMain: false,
            parent: detached,
            defaultBranch: nil,
            mainBranch: nil,
            branches: []
        ).base(remote: "origin")
        #expect(fromHead?.name == "9f3c2ab")
    }

    @Test("A project of a workspace of several repositories compares with the base it was made from")
    func workspaceBase() {
        let base = ReviewBaseLookup(
            branch: "feature/x",
            isMain: false,
            defaultBranch: "main",
            mainBranch: "develop",
            workspaceBase: "release",
            branches: ["main", "develop", "release"]
        ).base(remote: "origin")
        #expect(base == ReviewBase(name: "release", source: .workspaceBase))
    }

    @Test("An external worktree takes the main checkout's branch; agents' copies and externals start on vs")
    func externalAndInitial() {
        #expect(find(branch: "topic") == ReviewBase(name: "develop", source: .mainCheckout))
        #expect(ReviewComparison.initial(kind: .main) == .uncommitted)
        #expect(ReviewComparison.initial(kind: .external) == .sinceBase)
        let owner = AgentWorktreeOwner(agent: "claude", displayName: "Claude")
        #expect(ReviewComparison.initial(kind: .agent(owner)) == .sinceBase)
    }

    @Test("The base list leaves out agents' branches: known prefixes, and worktree- ones checked out in a copy")
    func agentBranchesOutOfChoices() {
        func local(_ name: String) -> BranchRef {
            BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "1")
        }
        let refs = [
            local("develop"), local("worktree-agent-a1b2c3d"), local("worktree-mine"), local("worktree-named"),
            local("codex/fix"), local("copilot/x"),
            BranchRef(name: "origin/codex/y", fullName: "refs/remotes/origin/codex/y", kind: .remote, target: "2"),
        ]
        let choices = ReviewStore.baseChoices(
            refs,
            branch: nil,
            found: nil,
            busy: BusyBranches(
                agentCopies: ["worktree-named"],
                agentPrefixes: AgentDefinitions.known.registry.worktreeConventions.flatMap(\.provingBranchPrefixes)
            )
        )
        #expect(choices.map(\.name) == ["develop", "worktree-mine"])
    }

    private static func local(_ name: String, upstream: String? = nil) -> BranchRef {
        BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "1", upstream: upstream)
    }

    private static func remote(_ name: String) -> BranchRef {
        BranchRef(name: name, fullName: "refs/remotes/\(name)", kind: .remote, target: "2")
    }

    @Test("Base lists hide branches checked out in a workspace and their upstreams, not worktree- names")
    func busyBranchesByFact() {
        let refs = [
            Self.local("main", upstream: "origin/main"), Self.local("worktree-ssh-keys"),
            Self.local("feature/login", upstream: "origin/feature/login"), Self.local("ws-3"),
            Self.remote("origin/HEAD"), Self.remote("origin/main"), Self.remote("origin/feature/login"),
            Self.remote("origin/worktree-old"), Self.remote("origin/ws-3"),
        ]
        let busy = BusyBranches(workspaces: ["feature/login", "ws-3"])
        let choices = ReviewStore.baseChoices(refs, branch: "main", found: "origin/main", busy: busy)
        // ws-3 has no upstream, so a same-named origin branch is nobody's and stays.
        #expect(choices.map(\.name) == ["worktree-ssh-keys", "origin/worktree-old", "origin/ws-3"])
    }

    @Test("A shared upstream a workspace branch tracks too stays in the base lists")
    func sharedUpstreamStays() {
        let refs = [
            Self.local("main", upstream: "origin/main"), Self.local("develop"),
            Self.local("fix", upstream: "origin/main"), Self.local("hotfix", upstream: "origin/develop"),
            Self.local("ws-4", upstream: "origin/login-form"),
            Self.remote("origin/main"), Self.remote("origin/develop"), Self.remote("origin/login-form"),
        ]
        let busy = BusyBranches(workspaces: ["fix", "hotfix", "ws-4"])
        let choices = ReviewStore.baseChoices(refs, branch: "fix", found: nil, busy: busy)
        // origin/main is tracked by main, origin/develop is named after develop; only ws-4 has origin/login-form.
        #expect(choices.map(\.name) == ["main", "develop", "origin/main", "origin/develop"])
    }

    // MARK: - The review

    /// The fakes open in Review; keep it while the test runs, the stores hold the project weakly.
    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore

        /// The target of the last diff read.
        var lastDiff: DiffTarget? { harness.git.state.withLock { $0.diffTargets.last } }
    }

    private func open(_ repository: ReviewRepository = ReviewRepository()) async -> Opened {
        var repository = repository
        if repository.diffs.isEmpty { repository.diffs = [modifiedDiff("a.txt")] }
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        return Opened(harness: harness, project: project, review: review)
    }

    private func show(_ copy: WorkspaceModel?, in review: ReviewStore) async {
        guard let copy else { return }
        review.review(copy)
        _ = await eventually { !review.isLoading && review.target === copy && !review.files.isEmpty }
    }

    @Test("Your branch starts on Uncommitted, a workspace on everything since main with its commits counted")
    func defaults() async {
        var repository = ReviewRepository()
        repository.ahead = 3
        let opened = await open(repository)
        let review = opened.review
        await show(opened.project.main, in: review)
        #expect(review.comparison == .uncommitted)
        #expect(review.commitsAhead == 0)
        await show(opened.project.workspaces.first, in: review)
        #expect(review.comparison == .sinceBase)
        #expect(review.compareBase == "main")
        #expect(review.foundBase?.note == "merges here")
        #expect(review.commitsAhead == 3)
        #expect(opened.lastDiff == .sinceMergeBase(base: "main"))
        #expect(opened.harness.git.state.withLock { $0.counted.last } == "main..HEAD")
    }

    @Test("An agent's copy compares with its parent's branch from the start")
    func agentCopyBase() async {
        var repository = ReviewRepository()
        repository.agentCopies = ["agent-a1"]
        let opened = await open(repository)
        let review = opened.review
        let copy = opened.project.agentWorktrees(of: opened.project.main).first
        #expect(copy != nil)
        await show(copy, in: review)
        #expect(review.comparison == .sinceBase)
        #expect(review.compareBase == "main")
        #expect(review.foundBase?.source == .parentWorkspace)
        #expect(review.foundBase?.label == "vs \(review.name(of: opened.project.main)) (parent)")
        #expect(opened.lastDiff == .sinceMergeBase(base: "main"))
    }

    @Test("Worktrees nested in a copy are not its untracked files")
    func nestedWorktreesLeftOut() async {
        var repository = ReviewRepository()
        repository.untracked = [".claude/worktrees/agent-a1", "notes.txt"]
        repository.nestedInMain = [".claude/worktrees/agent-a1"]
        let opened = await open(repository)
        let review = opened.review
        await show(opened.project.main, in: review)
        _ = await eventually { review.files.contains { $0.path == "notes.txt" } }
        #expect(review.files.filter { $0.kind == .untracked }.map(\.path) == ["notes.txt"])
    }

    @Test("The switch and a picked base last per copy and branch while the project is open")
    func remembered() async {
        let opened = await open()
        let review = opened.review
        let workspace = opened.project.workspaces.first
        await show(workspace, in: review)
        review.compare(.uncommitted)
        _ = await eventually { !review.isLoading && !review.files.isEmpty }
        #expect(opened.lastDiff == .workingTree)
        await show(opened.project.main, in: review)
        await show(workspace, in: review)
        #expect(review.comparison == .uncommitted)
        review.pickBase("release")
        _ = await eventually { !review.isLoading && !review.files.isEmpty }
        #expect(review.comparison == .sinceBase)
        #expect(review.compareBase == "release")
        #expect(opened.lastDiff == .sinceMergeBase(base: "release"))
        review.pickBase("main")
        #expect(review.compareBase == "main")
    }

    @Test("The vs side names the copy's branch and its base; an agent's copy its parent")
    func compareLabel() async {
        var repository = ReviewRepository()
        repository.agentCopies = ["agent-a1"]
        let opened = await open(repository)
        let review = opened.review
        let workspace = opened.project.workspaces.first
        await show(workspace, in: review)
        let branch = workspace?.branch ?? ""
        #expect(review.compareLabel == ReviewCompareLabel(branch: branch, base: "main", opensBaseList: true))
        let copy = opened.project.agentWorktrees(of: opened.project.main).first
        await show(copy, in: review)
        let parent = review.name(of: opened.project.main)
        #expect(review.compareLabel?.base == parent)
        #expect(review.compareLabel?.note == "(parent)")
        #expect(review.compareLabel?.opensBaseList == true)
    }

    @Test("Diff with a branch shows your branch against it, as a pick in the base list")
    func reviewAgainstBranch() async {
        let opened = await open()
        let review = opened.review
        await show(opened.project.workspaces.first, in: review)

        review.review(against: "release", in: opened.project)

        #expect(review.target === opened.project.main)
        _ = await eventually { !review.isLoading && !review.files.isEmpty }
        #expect(review.comparison == .sinceBase)
        #expect(review.compareBase == "release")
        #expect(review.compareLabel?.branch == review.name(of: opened.project.main))
        #expect(review.compareLabel?.base == "release")
        #expect(opened.lastDiff == .sinceMergeBase(base: "release"))
        #expect(opened.project.viewState.isChangesPanelShown)
    }

    @Test("The base list names the base compared with, the found one and the other branches")
    func baseList() async throws {
        var repository = ReviewRepository()
        repository.refs = [
            BranchRef(name: "main", fullName: "refs/heads/main", kind: .local, target: "1"),
            BranchRef(name: "release", fullName: "refs/heads/release", kind: .local, target: "2"),
        ]
        let opened = await open(repository)
        let review = opened.review
        await show(opened.project.workspaces.first, in: review)
        let list = try #require(await review.baseList())
        #expect(list.current == "main")
        #expect(list.found?.name == "main")
        #expect(list.branches.map(\.name) == ["release"])
        review.compare(.uncommitted)
        #expect(await review.baseList() == nil)
    }

    @Test("The base list is not shown once the review left vs or the copy while it was read")
    func baseListMovedOn() async {
        let opened = await open()
        let review = opened.review
        let refs = opened.harness.git.heldCalls
        await show(opened.project.workspaces.first, in: review)

        refs.hold("refs")
        let leftVs = Task { await review.baseList() }
        #expect(await eventually { refs.waiting == 1 })
        review.compare(.uncommitted)
        refs.release()
        #expect(await leftVs.value == nil)

        review.compare(.sinceBase)
        #expect(await eventually { !review.isLoading && review.comparison == .sinceBase })
        refs.hold("refs")
        let leftCopy = Task { await review.baseList() }
        #expect(await eventually { refs.waiting == 1 })
        review.review(opened.project.main)
        refs.release()
        #expect(await leftCopy.value == nil)
    }

    @Test("Without a base your branch shows only Uncommitted and cannot switch")
    func noBase() async {
        let opened = await open()
        let review = opened.review
        await show(opened.project.main, in: review)
        #expect(review.compareBase == nil)
        review.compare(.sinceBase)
        #expect(review.comparison == .uncommitted)
    }

    @Test("Only files git status lists as changed go into Rollback against the base, as status has them")
    func uncommittedFiles() {
        let files = [
            ReviewFile(path: "a.txt", kind: .added, additions: 3, deletions: 0),
            ReviewFile(path: "b.txt", kind: .modified, additions: 1, deletions: 1),
            ReviewFile(path: "new.txt", kind: .untracked, additions: 1, deletions: 0),
        ]
        let changes = [
            FileChange(path: "a.txt", kind: .modified),
            FileChange(path: "new.txt", kind: .untracked),
        ]
        let found = ReviewStore.uncommitted(files, changes: changes)
        #expect(found.map(\.path) == ["a.txt"])
        #expect(found.first?.kind == .modified)
    }
}
