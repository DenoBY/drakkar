import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review delete, merge and push of worktrees")
struct ReviewFinishTests {
    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
    }

    /// The `fix` workspace with an agent's copy `agent-1` of it.
    private static func withChild(_ change: (inout ReviewRepository) -> Void = { _ in }) -> ReviewRepository {
        var repository = ReviewRepository()
        repository.agentCopies = ["agent-1"]
        repository.agentParents = ["agent-1": "fix"]
        change(&repository)
        return repository
    }

    private func open(_ repository: ReviewRepository) async throws -> Opened {
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        return Opened(harness: harness, project: project, review: review, workspace: workspace)
    }

    @Test("Merge with a Delete that did not go through says where the stash keeps the changes")
    func mergeKeptWorkspaceTellsStash() async throws {
        let opened = try await open(Self.withChild())
        let facts = MergeFacts(
            workspace: opened.workspace,
            branch: "worktree-fix",
            target: "main",
            into: opened.review.mergeTarget(of: opened.workspace),
            commits: [],
            fileCount: 0,
            additions: 0,
            deletions: 0,
            uncommittedInTarget: 0,
            message: "",
            unsentNotes: 0,
            uncommittedInWorkspace: [],
            key: ""
        )
        // What this Mac's host answers for a merge that left main's changes in the stash, whose Delete kept the
        // workspace: git's own check turns a clashing stash into a conflict on real repositories.
        let went = MergeWent(
            tip: "head-fix",
            commit: "merged",
            stash: "abcdef123456",
            deleted: DeleteDone(outcome: .kept(DeleteRefusal(reason: "New uncommitted files: new.py")))
        )
        _ = await opened.review.finishMerged(
            facts,
            went,
            deleteAfter: true,
            delete: UUID(),
            asker: .dialog(generation: opened.review.dialogGeneration)
        )
        guard case .failure(let title, let detail) = opened.review.notice else {
            Issue.record("expected the notice that the workspace stays")
            return
        }
        #expect(title == "Merged; fix kept")
        #expect(detail.hasSuffix(" Your changes stay in stash abcdef1."))
    }

    @Test("Agents' copies have no Merge and no Push")
    func noMergeForCopies() async throws {
        let opened = try await open(Self.withChild())
        let copy = try #require(opened.project.agentWorktrees(of: opened.workspace).first)
        #expect(!opened.review.canMerge(copy))
        #expect(!opened.review.canPush(copy))
        #expect(opened.review.canMerge(opened.workspace))
        await opened.review.beginMerge(copy)
        #expect(opened.review.dialog.map { _ in true } == nil)
        await opened.review.push(copy)
        #expect(opened.harness.git.state.withLock { $0.pushes.isEmpty })
    }

    @Test("A ws-N branch is offered a type/slug name, renamed and pushed under one name")
    func renameAndPush() async throws {
        let opened = try await open(Self.withChild { $0.branches = ["fix": "ws-4"] })
        let proposal = try #require(opened.review.proposedBranchName(for: opened.workspace))
        #expect(proposal.current == "ws-4")
        #expect(proposal.type == "feature")
        #expect(proposal.name == "ws-4")
        let pushed = await opened.review.renameAndPush(opened.workspace, type: "feature", name: "Login redirect")
        #expect(pushed)
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames == ["ws-4 -> feature/login-redirect"])
        #expect(
            state.pushes == [
                PushRequest(branch: "feature/login-redirect", remoteBranch: "feature/login-redirect", setUpstream: true)
            ]
        )
        #expect(opened.workspace.branch == "feature/login-redirect")
        #expect(opened.review.proposedBranchName(for: opened.workspace) == nil)
    }

    @Test("A git refresh that listed worktrees before the rename keeps the renamed branch")
    func renameDuringRefresh() async throws {
        let opened = try await open(Self.withChild { $0.branches = ["fix": "ws-4"] })
        let (listed, listedSignal) = AsyncStream.makeStream(of: Void.self)
        let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)
        opened.harness.git.state.withLock { state in
            state.afterInventoryRead = {
                listedSignal.yield()
                for await _ in release { break }
            }
        }
        let refresh = Task { await opened.project.refreshGit() }
        for await _ in listed { break }
        #expect(await opened.review.renameAndPush(opened.workspace, type: "feature", name: "Login redirect"))
        releaseSignal.yield()
        await refresh.value
        #expect(opened.workspace.branch == "feature/login-redirect")
        await opened.project.refreshGit()
        #expect(opened.workspace.branch == "feature/login-redirect")
    }

    @Test("A name taken locally or on origin is refused before anything is renamed or pushed")
    func renameTakenName() async throws {
        let opened = try await open(
            Self.withChild {
                $0.branches = ["fix": "ws-4"]
                $0.localBranches = ["feature/login"]
                $0.remoteBranches = ["feature/signup", "feature/login-2"]
            }
        )
        let review = opened.review
        #expect(
            await review.checkBranchName("feature/login", for: opened.workspace)
                == .takenLocally(suggestion: "feature/login-3")
        )
        #expect(
            await review.checkBranchName("feature/signup", for: opened.workspace)
                == .takenOnOrigin(suggestion: "feature/signup-2")
        )
        #expect(await review.checkBranchName("main", for: opened.workspace) == .mainBranch)
        #expect(await review.checkBranchName("feature/free", for: opened.workspace) == .free)
        #expect(!(await review.renameAndPush(opened.workspace, type: "feature", name: "login")))
        #expect(!(await review.renameAndPush(opened.workspace, type: "feature", name: "signup")))
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames.isEmpty)
        #expect(state.pushes.isEmpty)
    }

    @Test("Create PR for a ws-N branch renames it to the name in the dialog and pushes it under that name")
    func pullRequestRenames() async throws {
        let opened = try await open(Self.withChild { $0.branches = ["fix": "ws-4"] })
        await opened.review.beginPullRequest(opened.workspace)
        guard case .pullRequest(let facts) = opened.review.dialog else {
            Issue.record("expected the pull request dialog")
            return
        }
        #expect(facts.proposal?.branch == "feature/ws-4")
        #expect(facts.remoteBranch == "feature/ws-4")
        _ = await eventually { opened.review.github == .ready }
        await opened.review.createPullRequest(
            remoteBranch: "feature/oauth",
            title: "OAuth",
            body: "",
            base: "main",
            isDraft: false
        )
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames == ["ws-4 -> feature/oauth"])
        #expect(state.pushes.map(\.branch) == ["feature/oauth"])
        #expect(state.pushes.map(\.remoteBranch) == ["feature/oauth"])
    }
}

extension ReviewStore {
    /// Deletes with the dialog's defaults, agreeing to lose the workspace's own uncommitted files.
    func runDeleteWithOwnWork() async {
        guard case .delete(let facts) = dialog else { return }
        await runDelete(choice: facts.confirmingOwnWork(facts.defaultChoice))
    }
}
