import DrakkarModel
import Foundation
import Testing

extension WorktreeRemovalPlanTests {
    static let childPath = "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-2"

    func child(of parent: String) -> ClassifiedWorktree {
        var worktree = classified(Self.childPath, kind: .workspace, parent: parent, branch: "feature/login-form")
        worktree.marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: Self.mainPath,
            name: "ws-2",
            branch: "feature/login-form",
            base: "ws-1",
            parent: parent,
            parentBranch: "ws-1",
            createdBy: .agent
        )
        return worktree
    }

    @Test("Deleting a parent workspace keeps its child workspace and names it as kept")
    func childWorkspaceStays() throws {
        let worktrees = [main, workspace, child(of: Self.wsPath)]
        let facts = [Self.wsPath: RemovalFacts(), Self.childPath: RemovalFacts()]
        let steps = try #require(stepsOf(try plan(Self.wsPath, worktrees, facts: facts)))
        #expect(steps.contains(.remove(url(Self.wsPath), force: .none)))
        #expect(!steps.contains(.remove(url(Self.childPath), force: .none)))
        let kept = WorktreeRemovalPlan.keptChildren(of: url(Self.wsPath), in: worktrees)
        #expect(kept.map(\.worktree.path) == [url(Self.childPath)])
        #expect(WorktreeRemovalPlan.keptChildren(of: url(Self.childPath), in: worktrees).isEmpty)
    }
}

struct WorktreeRemovalPlanTests {
    static let mainPath = "/Users/me/repo"
    static let wsPath = "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-1"
    static let agentPath = wsPath + "/.claude/worktrees/agent-a1"
    static let nestedPath = agentPath + "/.claude/worktrees/agent-b2"

    let claudeOwner = WorktreeKind.agent(AgentWorktreeOwner(agent: "claude", displayName: "Claude"))

    func url(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    func classified(
        _ path: String,
        kind: WorktreeKind,
        parent: String?,
        branch: String? = nil,
        lock: WorktreeLock? = nil,
        prunable: Bool = false
    ) -> ClassifiedWorktree {
        ClassifiedWorktree(
            worktree: Worktree(
                path: url(path),
                head: "abc",
                branch: branch,
                isDetached: branch == nil,
                prunableReason: prunable ? "gitdir file points to non-existent location" : nil
            ),
            kind: kind,
            parent: parent.map(url),
            lock: lock
        )
    }

    var main: ClassifiedWorktree {
        classified(Self.mainPath, kind: .main, parent: nil, branch: "main")
    }

    var workspace: ClassifiedWorktree {
        classified(Self.wsPath, kind: .workspace, parent: Self.mainPath, branch: "ws-1")
    }

    func agent(lock: WorktreeLock? = nil) -> ClassifiedWorktree {
        classified(Self.agentPath, kind: claudeOwner, parent: Self.wsPath, branch: "worktree-agent-a1", lock: lock)
    }

    func plan(
        _ target: String,
        _ worktrees: [ClassifiedWorktree],
        facts: [String: RemovalFacts],
        teardown: Bool = false,
        choice: RemovalChoice = RemovalChoice()
    ) throws -> WorktreeRemovalPlan {
        try WorktreeRemovalPlan.make(
            target: url(target),
            worktrees: worktrees,
            facts: Dictionary(uniqueKeysWithValues: facts.map { (url($0.key), $0.value) }),
            hasTeardown: teardown,
            choice: choice
        )
    }

    func stepsOf(_ plan: WorktreeRemovalPlan) -> [RemovalStep]? {
        if case .steps(let steps) = plan { steps } else { nil }
    }

    func summaryOf(_ plan: WorktreeRemovalPlan) -> RemovalSummary? {
        if case .needsConfirmation(let summary) = plan { summary } else { nil }
    }

    @Test("Without work, children go first, then the target, then branches")
    func noWork() throws {
        let result = try plan(
            Self.wsPath,
            [main, workspace, agent()],
            facts: [
                Self.wsPath: RemovalFacts(mergedIntoBase: true), Self.agentPath: RemovalFacts(mergedIntoBase: true),
            ]
        )
        #expect(
            stepsOf(result) == [
                .remove(url(Self.agentPath), force: .none),
                .remove(url(Self.wsPath), force: .none),
                .deleteBranch("worktree-agent-a1", force: false),
                .deleteBranch("ws-1", force: false),
            ]
        )
    }

    @Test("Teardown runs after the nested copies, right before the target, and its failure does not stop the removal")
    func teardownBeforeTarget() throws {
        let result = try plan(
            Self.wsPath,
            [main, workspace, agent()],
            facts: [Self.wsPath: RemovalFacts(), Self.agentPath: RemovalFacts()],
            teardown: true,
            choice: RemovalChoice(deleteBranch: .keep)
        )
        let steps = try #require(stepsOf(result))
        #expect(
            Array(steps.prefix(3)) == [
                .remove(url(Self.agentPath), force: .none),
                .teardown(url(Self.wsPath)),
                .remove(url(Self.wsPath), force: .none),
            ]
        )
        #expect(RemovalStep.teardown(url(Self.wsPath)).continuesOnFailure == true)
        #expect(steps.contains(.teardown(url(Self.agentPath))) == false)
        #expect(RemovalStep.remove(url(Self.wsPath), force: .none).continuesOnFailure == false)
    }

    @Test("Uncommitted files in a child need confirmation, then go with --force: those files, no others")
    func uncommittedChild() throws {
        let worktrees = [main, workspace, agent()]
        let facts = [
            Self.wsPath: RemovalFacts(mergedIntoBase: true),
            Self.agentPath: RemovalFacts(uncommittedFiles: 3, uncommittedPaths: ["a", "b", "c"]),
        ]
        let asked = try #require(summaryOf(try plan(Self.wsPath, worktrees, facts: facts)))
        #expect(asked.losesWork)
        #expect(!asked.isBusy)
        #expect(asked.entries.map(\.worktree) == [url(Self.agentPath), url(Self.wsPath)])
        #expect(asked.entries.first?.uncommittedFiles == 3)

        let confirmed = try plan(Self.wsPath, worktrees, facts: facts, choice: RemovalChoice(confirmedLosingWork: true))
        #expect(
            stepsOf(confirmed) == [
                .remove(url(Self.agentPath), force: .dirty, confirmed: ["a", "b", "c"]),
                .remove(url(Self.wsPath), force: .none),
                .keepBranch("worktree-agent-a1", uniqueCommits: 0),
                .deleteBranch("ws-1", force: false),
            ]
        )
    }

    @Test("Unique commits keep an unmerged branch with ifMerged and need confirmation for force")
    func uniqueCommits() throws {
        let worktrees = [main, workspace]
        let facts = [Self.wsPath: RemovalFacts(uniqueCommits: 2)]
        let kept = try plan(Self.wsPath, worktrees, facts: facts)
        #expect(stepsOf(kept) == [.remove(url(Self.wsPath), force: .none), .keepBranch("ws-1", uniqueCommits: 2)])

        let forced = try plan(Self.wsPath, worktrees, facts: facts, choice: RemovalChoice(deleteBranch: .force))
        let asked = try #require(summaryOf(forced))
        #expect(asked.losesWork)
        #expect(asked.entries.first?.forceDeletedBranch == "ws-1")
        #expect(asked.entries.first?.lostCommits == 2)

        let confirmed = try plan(
            Self.wsPath,
            worktrees,
            facts: facts,
            choice: RemovalChoice(confirmedLosingWork: true, deleteBranch: .force)
        )
        #expect(stepsOf(confirmed) == [.remove(url(Self.wsPath), force: .none), .deleteBranch("ws-1", force: true)])
    }

    @Test("The agents' copies' branches follow copyBranches; an external worktree inside follows ifMerged")
    func copyBranches() throws {
        let external = classified(Self.wsPath + "/lib", kind: .external, parent: nil, branch: "lib")
        let worktrees = [main, workspace, agent(), external]
        let facts = [
            Self.wsPath: RemovalFacts(uniqueCommits: 1),
            Self.agentPath: RemovalFacts(uniqueCommits: 2),
            Self.wsPath + "/lib": RemovalFacts(uniqueCommits: 3),
        ]
        let kept = try plan(Self.wsPath, worktrees, facts: facts, choice: RemovalChoice(deleteBranch: .force))
        let asked = try #require(summaryOf(kept))
        #expect(asked.entries.map(\.lostCommits) == [0, 0, 1])

        let forced = RemovalChoice(confirmedLosingWork: true, deleteBranch: .force, copyBranches: .force)
        let unconfirmed = RemovalChoice(deleteBranch: .force, copyBranches: .force)
        let asking = try #require(summaryOf(try plan(Self.wsPath, worktrees, facts: facts, choice: unconfirmed)))
        #expect(asking.entries.map(\.forceDeletedBranch) == ["worktree-agent-a1", nil, "ws-1"])
        #expect(asking.entries.map(\.lostCommits) == [2, 0, 1])
        let steps = try #require(stepsOf(try plan(Self.wsPath, worktrees, facts: facts, choice: forced)))
        #expect(
            steps.filter { if case .remove = $0 { false } else { true } } == [
                .deleteBranch("worktree-agent-a1", force: true),
                .keepBranch("lib", uniqueCommits: 3),
                .deleteBranch("ws-1", force: true),
            ]
        )
    }

    @Test("A detached HEAD with unique commits needs confirmation")
    func detachedCommits() throws {
        let detached = classified(Self.wsPath, kind: .workspace, parent: Self.mainPath)
        let result = try plan(Self.wsPath, [main, detached], facts: [Self.wsPath: RemovalFacts(uniqueCommits: 1)])
        #expect(summaryOf(result)?.entries.first?.lostCommits == 1)
    }

    @Test("A live Claude lock needs confirmation, then is unlocked before removal")
    func liveClaudeLock() throws {
        let lock = WorktreeLock.agentLock(AgentLock(agent: .claude, holder: .subagent, name: "a1", pid: 42, start: nil))
        let worktrees = [main, workspace, agent(lock: lock)]
        let facts = [
            Self.wsPath: RemovalFacts(mergedIntoBase: true),
            Self.agentPath: RemovalFacts(busy: [.agentLock(agent: .claude, alive: true)], mergedIntoBase: true),
        ]
        let asked = try #require(summaryOf(try plan(Self.wsPath, worktrees, facts: facts)))
        #expect(asked.isBusy)
        #expect(!asked.losesWork)
        #expect(asked.entries.first?.busy == [.agentLock(agent: .claude, alive: true)])

        let confirmed = try plan(Self.wsPath, worktrees, facts: facts, choice: RemovalChoice(confirmedBusy: true))
        #expect(
            stepsOf(confirmed) == [
                .unlock(url(Self.agentPath)),
                .remove(url(Self.agentPath), force: .none),
                .remove(url(Self.wsPath), force: .none),
                .deleteBranch("worktree-agent-a1", force: false),
                .deleteBranch("ws-1", force: false),
            ]
        )
    }

    @Test("A Claude lock without word on its process counts as live")
    func agentLockWithoutFacts() throws {
        let lock = WorktreeLock.agentLock(AgentLock(agent: .claude, holder: .subagent, name: "a1", pid: 42, start: nil))
        let result = try plan(
            Self.wsPath,
            [main, workspace, agent(lock: lock)],
            facts: [Self.wsPath: RemovalFacts(), Self.agentPath: RemovalFacts()]
        )
        #expect(summaryOf(result)?.entries.first?.busy == [.agentLock(agent: .claude, alive: true)])
    }

    @Test("A dead Claude lock and a Drakkar lock are unlocked without confirmation")
    func deadClaudeLock() throws {
        let lock = WorktreeLock.agentLock(AgentLock(agent: .claude, holder: .subagent, name: "a1", pid: 42, start: nil))
        let drakkarLocked = classified(
            Self.wsPath,
            kind: .workspace,
            parent: Self.mainPath,
            branch: "ws-1",
            lock: .drakkar("creating")
        )
        let result = try plan(
            Self.wsPath,
            [main, drakkarLocked, agent(lock: lock)],
            facts: [
                Self.wsPath: RemovalFacts(),
                Self.agentPath: RemovalFacts(busy: [.agentLock(agent: .claude, alive: false)]),
            ],
            choice: RemovalChoice(deleteBranch: .keep)
        )
        #expect(
            stepsOf(result) == [
                .unlock(url(Self.agentPath)),
                .remove(url(Self.agentPath), force: .none),
                .unlock(url(Self.wsPath)),
                .remove(url(Self.wsPath), force: .none),
                .keepBranch("worktree-agent-a1", uniqueCommits: 0),
            ]
        )
    }

    @Test("A process an agent left behind needs no confirmation; anyone else's process does")
    func leftBehindProcess() throws {
        let left = RemovalFacts(busy: [.leftBehind(pid: 812, name: "ugrep")])
        let result = try plan(Self.wsPath, [main, workspace], facts: [Self.wsPath: left])
        #expect(stepsOf(result) == [.remove(url(Self.wsPath), force: .none), .keepBranch("ws-1", uniqueCommits: 0)])

        let other = RemovalFacts(busy: [.leftBehind(pid: 812, name: "ugrep"), .process(pid: 9, name: "nvim")])
        let asked = try #require(summaryOf(try plan(Self.wsPath, [main, workspace], facts: [Self.wsPath: other])))
        #expect(asked.isBusy)
    }

    @Test("A foreign lock needs confirmation and shows its reason")
    func foreignLock() throws {
        let locked = classified("/tmp/other", kind: .external, parent: nil, branch: "x", lock: .other("on usb"))
        let worktrees = [main, locked]
        let facts = ["/tmp/other": RemovalFacts()]
        let asked = try #require(summaryOf(try plan("/tmp/other", worktrees, facts: facts)))
        #expect(asked.entries.first?.busy == [.foreignLock(reason: "on usb")])

        let confirmed = try plan(
            "/tmp/other",
            worktrees,
            facts: facts,
            choice: RemovalChoice(confirmedBusy: true, deleteBranch: .keep)
        )
        #expect(stepsOf(confirmed) == [.unlock(url("/tmp/other")), .remove(url("/tmp/other"), force: .none)])
    }

    @Test("Nested copies two deep are removed deepest first; a child workspace elsewhere stays")
    func nestedOrder() throws {
        let nested = classified(Self.nestedPath, kind: claudeOwner, parent: Self.agentPath, branch: "worktree-agent-b2")
        // The marker-parented workspace lives elsewhere and outlives ws-1.
        let byMarker = classified(
            "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-2",
            kind: .workspace,
            parent: Self.wsPath,
            branch: "ws-2"
        )
        let result = try plan(
            Self.wsPath,
            [main, nested, byMarker, workspace, agent()],
            facts: [
                Self.wsPath: RemovalFacts(),
                Self.agentPath: RemovalFacts(),
                Self.nestedPath: RemovalFacts(),
                "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-2": RemovalFacts(),
            ],
            choice: RemovalChoice(deleteBranch: .keep)
        )
        let removed = try #require(stepsOf(result)).compactMap { step -> URL? in
            if case .remove(let url, _, _) = step { url } else { nil }
        }
        #expect(
            removed == [
                url(Self.nestedPath),
                url(Self.agentPath),
                url(Self.wsPath),
            ]
        )
    }

    @Test("An external worktree is removed like any other, children included")
    func externalTarget() throws {
        let external = classified("/tmp/ext", kind: .external, parent: nil, branch: "feature")
        let child = classified("/tmp/ext/.claude/worktrees/a", kind: claudeOwner, parent: "/tmp/ext", branch: "wa")
        // An external worktree inside the target has no parent but is deleted with the folder.
        let inside = classified("/tmp/ext/vendor/lib", kind: .external, parent: nil, branch: "lib")
        let result = try plan(
            "/tmp/ext",
            [main, external, child, inside],
            facts: [
                "/tmp/ext": RemovalFacts(mergedIntoBase: true),
                "/tmp/ext/.claude/worktrees/a": RemovalFacts(mergedIntoBase: true),
                "/tmp/ext/vendor/lib": RemovalFacts(uncommittedFiles: 1),
            ],
            teardown: true,
            choice: RemovalChoice(confirmedLosingWork: true)
        )
        #expect(
            stepsOf(result) == [
                .remove(url("/tmp/ext/.claude/worktrees/a"), force: .none),
                .remove(url("/tmp/ext/vendor/lib"), force: .dirty),
                .teardown(url("/tmp/ext")),
                .remove(url("/tmp/ext"), force: .none),
                .deleteBranch("wa", force: false),
                .keepBranch("lib", uniqueCommits: 0),
                .deleteBranch("feature", force: false),
            ]
        )
    }

    @Test("A child whose folder is gone drops its entry")
    func staleChild() throws {
        let gone = classified(Self.agentPath, kind: claudeOwner, parent: Self.wsPath, prunable: true)
        let result = try plan(
            Self.wsPath,
            [main, workspace, gone],
            facts: [Self.wsPath: RemovalFacts(), Self.agentPath: RemovalFacts()],
            choice: RemovalChoice(deleteBranch: .keep)
        )
        #expect(stepsOf(result) == [.dropStaleEntry(url(Self.agentPath)), .remove(url(Self.wsPath), force: .none)])
    }

    @Test("The main checkout, an unknown target and missing facts are refused")
    func refusals() {
        #expect(throws: WorktreeRemovalPlanError.mainCheckout) {
            try plan(Self.mainPath, [main], facts: [Self.mainPath: RemovalFacts()])
        }
        #expect(throws: WorktreeRemovalPlanError.unknownTarget(url("/nowhere"))) {
            try plan("/nowhere", [main], facts: [:])
        }
        #expect(throws: WorktreeRemovalPlanError.missingFacts(url(Self.agentPath))) {
            try plan(Self.wsPath, [main, workspace, agent()], facts: [Self.wsPath: RemovalFacts()])
        }
    }

    @Test("Siblings and the parent workspace stay")
    func siblingsStay() throws {
        let sibling = classified(
            "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-3",
            kind: .workspace,
            parent: Self.mainPath,
            branch: "ws-3"
        )
        let result = try plan(
            Self.agentPath,
            [main, workspace, sibling, agent()],
            facts: [Self.agentPath: RemovalFacts()],
            choice: RemovalChoice(deleteBranch: .keep)
        )
        #expect(stepsOf(result) == [.remove(url(Self.agentPath), force: .none)])
    }

    @Test("Agreeing to the target's own work loses only its files: never commits a -D of the user's would take")
    func confirmingOwnWorkLosesOnlyFiles() {
        let member = RemovedWorktree(
            path: url(Self.wsPath),
            kind: .workspace,
            branch: "ws-1",
            lock: nil,
            isMissing: false,
            busy: [],
            uncommitted: ["notes.txt"],
            uniqueCommits: 2,
            mergedIntoBase: false,
            head: "abc"
        )
        let snapshot = RemovalSnapshot(
            worktrees: [main, workspace],
            target: url(Self.wsPath),
            members: [member],
            teardown: nil
        )
        #expect(snapshot.confirmingOwnWork(RemovalChoice(deleteBranch: .keep)).confirmedLosingWork)
        #expect(!snapshot.confirmingOwnWork(RemovalChoice(deleteBranch: .force)).confirmedLosingWork)
        var squashed = snapshot
        squashed.squashedAtTip = true
        #expect(squashed.confirmingOwnWork(RemovalChoice(deleteBranch: .ifMerged)).confirmedLosingWork)
    }
}
