import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Merge, push and pull request of a linked workspace, and renames of a busy branch")
struct LinkedFinishTests {
    private static let backendRoot = URL(filePath: "/projects/backend/", directoryHint: .isDirectory)
    private static let backendTree = URL(filePath: "/links/ws-3/backend/", directoryHint: .isDirectory)

    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
    }

    /// The `fix` workspace, linked as `ws-3` with a worktree of `backend` when `linked`.
    private func open(linked: Bool = true, _ change: (inout ReviewRepository) -> Void = { _ in }) async throws
        -> Opened
    {
        var repository = ReviewRepository()
        change(&repository)
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        if linked {
            harness.store.links = [
                WorkspaceLink(
                    name: "ws-3",
                    branch: "ws-3",
                    primary: harness.root,
                    members: [
                        WorkspaceLink.Member(projectRoot: harness.root, worktree: workspace.path, base: "main"),
                        WorkspaceLink.Member(projectRoot: Self.backendRoot, worktree: Self.backendTree, base: "main"),
                    ]
                )
            ]
        }
        return Opened(harness: harness, project: project, review: review, workspace: workspace)
    }

    /// The other half holds two uncommitted files and one commit main does not have.
    private static func backendHasWork(_ repository: inout ReviewRepository) {
        repository.untrackedByCopy = ["backend": ["api.go", "db.go"]]
        repository.aheadByCopy = ["backend": 1]
    }

    // MARK: - The other half

    @Test("The warning names what the other half keeps, in the words of each action")
    func sentences() {
        let files = LinkedLeftover(name: "ws-3 in backend", uncommitted: 2, commits: 0, base: "main")
        let commit = LinkedLeftover(name: "ws-3 in backend", uncommitted: 0, commits: 1, base: "main")
        let both = LinkedLeftover(name: "ws-3 in backend", uncommitted: 2, commits: 1, base: "main")
        #expect(files.sentence(for: .merge) == "ws-3 in backend has 2 uncommitted files; they are not merged.")
        #expect(commit.sentence(for: .merge) == "ws-3 in backend has 1 commit not in main; it is not merged.")
        #expect(
            both.sentence(for: .merge)
                == "ws-3 in backend has 1 commit not in main and 2 uncommitted files; they are not merged."
        )
        #expect(
            commit.sentence(for: .pullRequest)
                == "ws-3 in backend has 1 commit not in main; it is not in this pull request."
        )
        #expect(
            files.sentence(for: .pullRequest)
                == "ws-3 in backend has 2 uncommitted files; they are not in this pull request."
        )
        #expect(commit.sentence(for: .push) == "ws-3 in backend has 1 unpushed commit; it was not pushed.")
        #expect(
            both.sentence(for: .push)
                == "ws-3 in backend has 1 unpushed commit and 2 uncommitted files; they were not pushed."
        )
        let clean = LinkedLeftover(name: "ws-3 in backend", uncommitted: 0, commits: 0, base: "main")
        #expect(clean.sentence(for: .merge) == nil)
    }

    @Test("Merge into of a linked workspace warns about the other half and still merges")
    func mergeWarns() async throws {
        let opened = try await open { Self.backendHasWork(&$0) }
        await opened.review.beginMerge(opened.workspace)
        guard case .merge(let facts) = opened.review.dialog else {
            Issue.record("expected the merge dialog")
            return
        }
        #expect(
            facts.linkedWarning
                == "ws-3 in backend has 1 commit not in main and 2 uncommitted files; they are not merged."
        )
        #expect(facts.refusal == nil)
        #expect(opened.harness.git.state.withLock { $0.counted }.contains("main..HEAD"))
    }

    @Test("A clean other half, or no link, gives no warning")
    func noWarning() async throws {
        let clean = try await open()
        await clean.review.beginMerge(clean.workspace)
        guard case .merge(let facts) = clean.review.dialog else {
            Issue.record("expected the merge dialog")
            return
        }
        #expect(facts.linkedWarning == nil)

        let plain = try await open(linked: false) { Self.backendHasWork(&$0) }
        await plain.review.beginMerge(plain.workspace)
        guard case .merge(let plainFacts) = plain.review.dialog else {
            Issue.record("expected the merge dialog")
            return
        }
        #expect(plainFacts.linkedWarning == nil)
    }

    @Test("Push of a linked workspace tells in its notice what the other half did not push")
    func pushWarns() async throws {
        let opened = try await open { Self.backendHasWork(&$0) }
        await opened.review.push(opened.workspace)
        #expect(
            opened.review.notice
                == .pushed(
                    remoteBranch: "worktree-fix",
                    localBranch: "worktree-fix",
                    workspace: opened.workspace.path,
                    linkedWarning:
                        "ws-3 in backend has 1 unpushed commit and 2 uncommitted files; they were not pushed."
                )
        )
    }

    @Test("Create pull request of a linked workspace warns about the other half")
    func pullRequestWarns() async throws {
        let opened = try await open { $0.aheadByCopy = ["backend": 1] }
        await opened.review.beginPullRequest(opened.workspace)
        guard case .pullRequest(let facts) = opened.review.dialog else {
            Issue.record("expected the pull request dialog")
            return
        }
        #expect(facts.linkedWarning == "ws-3 in backend has 1 commit not in main; it is not in this pull request.")
    }

    /// `fix` linked with `other`, a second workspace of the same project, as the link's primary member.
    private func openPair(_ change: (inout ReviewRepository) -> Void = { _ in }) async throws
        -> (Opened, other: WorkspaceModel)
    {
        let opened = try await open(linked: false) {
            $0.workspaces = ["fix", "other"]
            change(&$0)
        }
        let other = try #require(opened.project.workspaces.first { $0.folderName == "other" })
        opened.harness.store.links = [
            WorkspaceLink(
                name: "ws-3",
                branch: "ws-3",
                primary: opened.harness.root,
                members: [
                    WorkspaceLink.Member(projectRoot: opened.harness.root, worktree: other.path, base: "main"),
                    WorkspaceLink.Member(
                        projectRoot: opened.harness.root,
                        worktree: opened.workspace.path,
                        base: "main"
                    ),
                ]
            )
        ]
        return (opened, other)
    }

    @Test("The other half's main checkout on a detached HEAD counts its commits against the link's base")
    func detachedMainUsesLinkBase() async throws {
        let (opened, other) = try await openPair { $0.aheadByCopy = ["other": 1] }
        opened.harness.store.links[0].members[0].base = "develop"
        opened.project.main.update(branch: nil)
        let warning = await opened.review.linkedWarning(of: opened.workspace, for: .merge)
        #expect(warning?.hasSuffix("has 1 commit not in develop; it is not merged.") == true)
        #expect(opened.harness.git.state.withLock { $0.counted }.contains("develop..HEAD"))
        withExtendedLifetime(other) {}
    }

    // MARK: - Busy branch

    @Test("The other half's branch is not renamed while the link's agent in the primary half works")
    func linkedAgentRefuses() async throws {
        let (opened, other) = try await openPair { $0.branches = ["fix": "ws-4"] }
        let review = opened.review
        #expect(review.renameRefusal(of: opened.workspace) == nil)
        _ = opened.project.addTab(in: other.path, kind: .claude, start: .new(sessionID: UUID()))
        let refusal = "An agent in \(opened.workspace.name) is working. Rename the branch when it stops."
        #expect(review.renameRefusal(of: opened.workspace) == refusal)
        #expect(!(await review.renameAndPush(opened.workspace, type: "feature", name: "oauth")))
        #expect(review.notice == .failure(title: "Not renamed", detail: refusal))
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames.isEmpty)
        #expect(state.pushes.isEmpty)
    }

    @Test("A branch is not renamed while an agent in the workspace works or needs the user")
    func busyAgentRefuses() async throws {
        let opened = try await open(linked: false) { $0.branches = ["fix": "ws-4"] }
        let review = opened.review
        #expect(review.renameRefusal(of: opened.workspace) == nil)
        let tab = opened.project.addTab(in: opened.workspace.path, kind: .claude, start: .new(sessionID: UUID()))
        let pane = try #require(tab.orderedPanes.first)
        let name = opened.workspace.name
        #expect(
            review.renameRefusal(of: opened.workspace)
                == "An agent in \(name) is working. Rename the branch when it stops."
        )
        #expect(!(await review.renameAndPush(opened.workspace, type: "feature", name: "Login redirect")))
        #expect(
            review.notice
                == .failure(
                    title: "Not renamed",
                    detail: "An agent in \(name) is working. Rename the branch when it stops."
                )
        )
        opened.harness.store.handle(HookEvent(name: .permissionRequest, sessionID: "s", agentID: pane.agentID))
        #expect(await eventually { pane.displayStatus == .needsYou })
        #expect(
            review.renameRefusal(of: opened.workspace)
                == "An agent in \(name) needs you. Rename the branch when it stops."
        )
        opened.harness.store.handle(HookEvent(name: .stop, sessionID: "s", agentID: pane.agentID))
        #expect(await eventually { !pane.displayStatus.isBusy })
        #expect(review.renameRefusal(of: opened.workspace) == nil)
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames.isEmpty)
        #expect(state.pushes.isEmpty)
    }

    @Test("A branch checked out in another copy is not renamed, from Push branch or Create pull request")
    func otherCopyRefuses() async throws {
        let opened = try await open(linked: false) {
            $0.agentCopies = ["agent-1"]
            $0.agentParents = ["agent-1": "fix"]
            $0.branches = ["fix": "ws-4", "agent-1": "ws-4"]
        }
        let review = opened.review
        let copy = try #require(opened.project.agentWorktrees(of: opened.workspace).first)
        let refusal = "ws-4 is checked out in \(copy.name) too."
        #expect(review.renameRefusal(of: opened.workspace) == refusal)
        #expect(!(await review.renameAndPush(opened.workspace, type: "feature", name: "oauth")))
        #expect(review.notice == .failure(title: "Not renamed", detail: refusal))

        await review.beginPullRequest(opened.workspace)
        #expect(await eventually { review.github == .ready })
        await review.createPullRequest(
            remoteBranch: "feature/oauth",
            title: "OAuth",
            body: "",
            base: "main",
            isDraft: false
        )
        #expect(review.notice == .failure(title: "Not renamed", detail: refusal))
        #expect(review.dialog.map { _ in true } == true)
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames.isEmpty)
        #expect(state.pushes.isEmpty)
    }

    @Test("Keeping the branch's name pushes it even while its agent works")
    func keepingTheNamePushes() async throws {
        let opened = try await open(linked: false) { $0.branches = ["fix": "ws-4"] }
        _ = opened.project.addTab(in: opened.workspace.path, kind: .claude, start: .new(sessionID: UUID()))
        #expect(await opened.review.renameAndPush(opened.workspace, type: nil, name: "ws-4"))
        let state = opened.harness.git.state.withLock { $0 }
        #expect(state.renames.isEmpty)
        #expect(state.pushes.map(\.branch) == ["ws-4"])
    }
}
