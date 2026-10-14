import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review compare switch")
struct ReviewCompareTests {
    private static let pullRequest = ReviewBase(name: "release", source: .pullRequest(number: 12))

    private func find(
        branch: String?,
        isMain: Bool = false,
        pullRequest: ReviewBase? = nil,
        defaultBranch: String? = "main",
        mainBranch: String? = "develop",
        branches: Set<String> = ["main", "develop", "release", "origin/main"]
    ) -> ReviewBase? {
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: isMain,
            pullRequest: pullRequest,
            defaultBranch: defaultBranch,
            mainBranch: mainBranch,
            branches: branches
        )
        return lookup.base(remote: "origin")
    }

    // MARK: - Finding the base

    @Test("A workspace takes its PR target, then the branch Merge goes into, then the default branch")
    func workspaceOrder() {
        #expect(find(branch: "worktree-fix", pullRequest: Self.pullRequest) == Self.pullRequest)
        #expect(find(branch: "worktree-fix") == ReviewBase(name: "develop", source: .mainCheckout))
        #expect(find(branch: "worktree-fix", mainBranch: nil) == ReviewBase(name: "main", source: .defaultBranch))
    }

    @Test("Your branch takes its PR target, then the default branch, then the main checkout's")
    func mainOrder() {
        #expect(find(branch: "feature", isMain: true, pullRequest: Self.pullRequest) == Self.pullRequest)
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

    @Test("A base only on origin is taken as origin's; a missing one is skipped")
    func remoteOnly() {
        #expect(
            find(branch: "feature", isMain: true, branches: ["origin/main"])
                == ReviewBase(name: "origin/main", source: .defaultBranch)
        )
        let gone = ReviewBase(name: "gone", source: .pullRequest(number: 3))
        #expect(
            find(branch: "worktree-fix", pullRequest: gone) == ReviewBase(name: "develop", source: .mainCheckout)
        )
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

    @Test("Without a base your branch shows only Uncommitted and cannot switch")
    func noBase() async {
        let opened = await open()
        let review = opened.review
        await show(opened.project.main, in: review)
        #expect(review.compareBase == nil)
        review.compare(.sinceBase)
        #expect(review.comparison == .uncommitted)
    }

    @Test("A pull request found later moves the base to its target and reads the changes again")
    func pullRequestBase() async {
        var repository = ReviewRepository()
        repository.upstream = "origin/fix"
        repository.pullRequest = PullRequest(
            number: 12,
            url: URL(filePath: "/pr/12"),
            title: "Fix",
            state: .open,
            isDraft: false,
            base: "release",
            head: "fix"
        )
        repository.refs = [BranchRef(name: "release", fullName: "refs/heads/release", kind: .local, target: "r")]
        let opened = await open(repository)
        let review = opened.review
        await show(opened.project.workspaces.first, in: review)
        _ = await eventually { review.compareBase == "release" && !review.isLoading }
        #expect(review.foundBase == ReviewBase(name: "release", source: .pullRequest(number: 12)))
        #expect(opened.lastDiff == .sinceMergeBase(base: "release"))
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
