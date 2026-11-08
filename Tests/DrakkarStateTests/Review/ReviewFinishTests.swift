import DrakkarModel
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

    private func deleteFacts(_ review: ReviewStore) throws -> DeleteFacts {
        guard case .delete(let facts) = review.dialog else {
            Issue.record("expected the delete dialog")
            throw CancellationError()
        }
        return facts
    }

    /// Folder names of the worktrees each `remove` step took, in order.
    private func removedFolders(_ opened: Opened) -> [String] {
        opened.harness.git.state.withLock { state in
            state.plans.flatMap { steps in
                steps.compactMap { step -> String? in
                    if case .remove(let url, _, _) = step { url.lastPathComponent } else { nil }
                }
            }
        }
    }

    @Test("Delete of a workspace whose agent's copy holds uncommitted work waits for the user's confirmation")
    func childWorkNeedsConfirmation() async throws {
        let opened = try await open(Self.withChild { $0.untrackedByCopy = ["agent-1": ["wip.py"]] })
        await opened.review.beginDelete(opened.workspace)
        let facts = try deleteFacts(opened.review)
        #expect(facts.children.map(\.name) == ["agent-1"])
        #expect(facts.children.first?.uncommitted == ["wip.py"])
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected a confirmation")
            return
        }
        #expect(summary.losesWork)
        await opened.review.runDelete(choice: facts.defaultChoice)
        #expect(opened.harness.git.state.withLock { $0.plans.isEmpty })
        #expect(opened.project.workspaces.count == 1)
        var confirmed = facts.defaultChoice
        confirmed.confirmedLosingWork = true
        await opened.review.runDelete(choice: confirmed)
        #expect(removedFolders(opened) == ["agent-1", "fix"])
        let steps = opened.harness.git.state.withLock { $0.plans.first ?? [] }
        #expect(steps.contains(.remove(facts.children[0].path, force: .dirty, confirmed: ["wip.py"])))
        #expect(steps.contains(.deleteBranch("worktree-fix", force: false)))
        #expect(opened.project.workspaces.isEmpty)
    }

    @Test("The first Delete dialog does not let a copy's work go with its Delete button")
    func legacyDialogKeepsChildWork() async throws {
        let opened = try await open(Self.withChild { $0.untrackedByCopy = ["agent-1": ["wip.py"]] })
        await opened.review.beginDelete(opened.workspace)
        await opened.review.runDeleteWithOwnWork()
        #expect(opened.harness.git.state.withLock { $0.plans.isEmpty })
    }

    @Test("A busy agent's copy needs its own confirmation, then goes")
    func busyChild() async throws {
        let opened = try await open(Self.withChild { $0.busy = ["agent-1": [.process(pid: 42, name: "node")]] })
        await opened.review.beginDelete(opened.workspace)
        let facts = try deleteFacts(opened.review)
        #expect(facts.children.first?.isBusy == true)
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected a confirmation")
            return
        }
        #expect(summary.isBusy)
        #expect(!summary.losesWork)
        var confirmed = facts.defaultChoice
        confirmed.confirmedBusy = true
        await opened.review.runDelete(choice: confirmed)
        #expect(removedFolders(opened) == ["agent-1", "fix"])
    }

    @Test("A failed teardown is reported and the removal goes on")
    func teardownFails() async throws {
        let opened = try await open(
            Self.withChild {
                $0.teardown = .finished(ProcessResult(status: 1, stderr: Data("No such container\n".utf8)))
            }
        )
        opened.project.updatePreferences { $0.teardownCommand = "make down" }
        await opened.review.beginDelete(opened.workspace)
        let facts = try deleteFacts(opened.review)
        #expect(facts.teardown == "make down")
        #expect(facts.outcome == .ready)
        await opened.review.runDelete(choice: facts.defaultChoice)
        let steps = opened.harness.git.state.withLock { $0.plans.first ?? [] }
        #expect(steps.firstIndex(of: .teardown(facts.removed.path)) == 1)
        #expect(removedFolders(opened) == ["agent-1", "fix"])
        guard case .deleted(let title, let detail, let teardownFailed, let output, _) = opened.review.notice else {
            Issue.record("expected a teardown notice")
            return
        }
        #expect(title == "Deleted fix · teardown failed")
        #expect(teardownFailed)
        #expect(detail.contains("code 1"))
        #expect(detail.contains("No such container"))
        #expect(output == TeardownOutput(workspace: "fix", text: "No such container"))
    }

    // Regression: the merged notice replaced the Delete one, so a failed teardown went unreported.
    @Test("Merge with Delete keeps the notice of a failed teardown; a plain one says it merged")
    func mergeKeepsTeardownNotice() async throws {
        let opened = try await open(
            Self.withChild {
                $0.teardown = .finished(ProcessResult(status: 1, stderr: Data("No such container\n".utf8)))
                $0.mergeOutcome = .merged(head: "merged", uncommitted: .keptInStash(commit: "abcdef123456"))
            }
        )
        opened.project.updatePreferences { $0.teardownCommand = "make down" }
        await opened.review.beginMerge(opened.workspace)
        await opened.review.runMerge(.mergeCommit, deleteAfter: true)
        #expect(removedFolders(opened) == ["agent-1", "fix"])
        guard case .deleted(let title, let detail, let teardownFailed, _, _) = opened.review.notice else {
            Issue.record("expected the teardown notice")
            return
        }
        #expect(title == "Deleted fix · teardown failed")
        #expect(teardownFailed)
        #expect(detail.hasSuffix("Your changes stay in stash abcdef1."))

        let plain = try await open(Self.withChild())
        await plain.review.beginMerge(plain.workspace)
        await plain.review.runMerge(.mergeCommit, deleteAfter: true)
        guard case .merged(_, _, _, _, let deleted, _, _, _, _) = plain.review.notice else {
            Issue.record("expected the merged notice")
            return
        }
        #expect(deleted)
    }

    @Test("Merge with a Delete that did not go through says why, and where the stash keeps the changes")
    func mergeKeptWorkspaceTellsStash() async throws {
        let opened = try await open(
            Self.withChild {
                $0.untrackedDuringMerge = ["new.py"]
                $0.mergeOutcome = .merged(head: "merged", uncommitted: .keptInStash(commit: "abcdef123456"))
            }
        )
        await opened.review.beginMerge(opened.workspace)
        await opened.review.runMerge(.mergeCommit, deleteAfter: true)
        #expect(removedFolders(opened).isEmpty)
        guard case .failure(let title, let detail) = opened.review.notice else {
            Issue.record("expected the notice that the workspace stays")
            return
        }
        #expect(title == "Merged; fix kept")
        #expect(detail == "New uncommitted files: new.py Your changes stay in stash abcdef1.")
    }

    @Test("Merge with a Delete that a copy inside keeps names the copy and what holds it")
    func mergeKeptForCopyNamesIt() async throws {
        let dirtyCopy: (inout ReviewRepository) -> Void = { $0.untrackedByCopy = ["agent-1": ["wip.py", "notes.md"]] }
        struct Case {
            let way: MergeWay
            let change: (inout ReviewRepository) -> Void
            let detail: String
            init(_ way: MergeWay, _ change: @escaping (inout ReviewRepository) -> Void, _ detail: String) {
                self.way = way
                self.change = change
                self.detail = detail
            }
        }
        let cases: [Case] = [
            Case(.mergeCommit, dirtyCopy, "agent-1 has 2 uncommitted files."),
            Case(
                .mergeCommit,
                { $0.busy = ["agent-1": [.process(pid: 42, name: "node")]] },
                "node (pid 42) runs in agent-1."
            ),
            Case(
                .mergeCommit,
                { $0.busy = ["agent-1": [.foreignLock(reason: "backup.")]] },
                "agent-1 is locked: backup."
            ),
            // The workspace's own files the Merge dialog listed are agreed to go; only the copy's work is named.
            Case(
                .squash,
                {
                    dirtyCopy(&$0)
                    $0.untrackedByCopy["fix"] = ["draft.txt"]
                    $0.mergeOutcome = .merged(head: "merged", uncommitted: .keptInStash(commit: "abcdef123456"))
                },
                "agent-1 has 2 uncommitted files."
            ),
        ]
        for item in cases {
            let detail = item.detail
            let opened = try await open(Self.withChild(item.change))
            await opened.review.beginMerge(opened.workspace)
            await opened.review.runMerge(item.way, deleteAfter: true)
            #expect(removedFolders(opened).isEmpty)
            guard case .failure(let title, let shown) = opened.review.notice else {
                Issue.record("expected the notice that the workspace stays")
                continue
            }
            #expect(title == "Merged; fix kept")
            #expect(shown.hasPrefix(detail + " Delete it from Review to confirm."), "\(shown)")
        }
    }

    @Test("An unmerged branch stays unless the user agrees to lose its commits")
    func unmergedBranchKept() async throws {
        let opened = try await open(
            Self.withChild {
                $0.agentCopies = []
                $0.ahead = 2
                $0.uniqueCommits = ["worktree-fix": 2]
            }
        )
        await opened.review.beginDelete(opened.workspace)
        let facts = try deleteFacts(opened.review)
        #expect(facts.defaultChoice.deleteBranch == .ifMerged)
        #expect(facts.lostWithBranch == 2)
        #expect(facts.outcome == .ready)
        var force = facts.defaultChoice
        force.deleteBranch = .force
        guard case .needsConfirmation(let summary) = facts.outcome(for: force) else {
            Issue.record("expected a confirmation for -D")
            return
        }
        #expect(summary.entries.last?.lostCommits == 2)
        await opened.review.runDelete(choice: facts.defaultChoice)
        let steps = opened.harness.git.state.withLock { $0.plans.first ?? [] }
        #expect(steps.contains(.keepBranch("worktree-fix", uniqueCommits: 2)))
        #expect(!steps.contains { if case .deleteBranch = $0 { true } else { false } })
        guard case .deleted(let title, _, let teardownFailed, _, _) = opened.review.notice else {
            Issue.record("expected a kept-branch notice")
            return
        }
        #expect(title == "Deleted fix; a branch stays")
        #expect(!teardownFailed)
    }

    @Test("Work that appears after the dialog opened is not lost with a confirmation given before it")
    func recheckAfterAwait() async throws {
        let opened = try await open(Self.withChild())
        await opened.review.beginDelete(opened.workspace)
        let facts = try deleteFacts(opened.review)
        #expect(facts.outcome == .ready)
        opened.harness.git.state.withLock { $0.untrackedByCopy = ["agent-1": ["late.py"]] }
        var confirmed = facts.defaultChoice
        confirmed.confirmedLosingWork = true
        await opened.review.runDelete(choice: confirmed)
        #expect(opened.harness.git.state.withLock { $0.plans.isEmpty })
        let fresh = try deleteFacts(opened.review)
        #expect(fresh.children.first?.uncommitted == ["late.py"])
        guard case .failure(let title, let detail) = opened.review.notice else {
            Issue.record("expected a notice that it changed")
            return
        }
        #expect(title == "fix not deleted: it changed")
        #expect(detail.contains("late.py"))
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

    @Test("Delete after a squash merge takes the branch with -D only at the squashed tip, with the copies in it")
    func squashDeleteWithChild() async throws {
        let opened = try await open(
            Self.withChild {
                $0.commits = [commit("1", "first")]
                $0.commitsAfterMerge = $0.commits
                $0.ahead = 1
                $0.uniqueCommits = ["worktree-fix": 1]
            }
        )
        await opened.review.beginMerge(opened.workspace)
        await opened.review.runMerge(.squash, deleteAfter: true)
        #expect(removedFolders(opened) == ["agent-1", "fix"])
        let steps = opened.harness.git.state.withLock { $0.plans.first ?? [] }
        #expect(steps.contains(.deleteBranch("worktree-fix", force: true)))
    }
}

extension ReviewStore {
    /// Deletes with the dialog's defaults, agreeing to lose the workspace's own uncommitted files.
    func runDeleteWithOwnWork() async {
        guard case .delete(let facts) = dialog else { return }
        await runDelete(choice: facts.confirmingOwnWork(facts.defaultChoice))
    }
}
