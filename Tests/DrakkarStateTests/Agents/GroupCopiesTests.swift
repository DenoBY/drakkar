import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The row of a subagent's copy of a workspace of a folder of several repositories without git: the copy's
/// folder, which Review opens with every project's copy and Clean up removes as a whole.
@MainActor
@Suite("Subagents' copies of a workspace of several repositories in the sidebar", .serialized)
struct GroupCopiesTests {
    private let agent = GroupAgentTests()

    /// A subagent's copy of the workspace whose `api` copy the subagent switched to a branch of its own, which
    /// keeps the copy from the removal on its stop: only Clean up takes it.
    private func keptCopy(_ fixture: GroupAgentTests.Fixture, name: String) async throws -> URL {
        agent.send(fixture, .sessionStart)
        agent.send(fixture, .subagentStart, subagent: name)
        let copy = try await agent.makeCopy(fixture, name: "agent-\(name)")
        try await fixture.disk.git("switch", "--quiet", "-c", "scratch-\(name)", in: copy.appending(path: "api"))
        await agent.refresh(fixture)
        agent.send(fixture, .subagentStop, subagent: name, cwd: copy)
        #expect(await agent.settled(fixture))
        #expect(fixture.disk.exists(copy.appending(path: "api/shared.txt")))
        return copy
    }

    @Test("The copy's row is its folder; Review of it shows every project's copy")
    func rowIsTheFolder() async throws {
        let fixture = try await agent.fixture()
        agent.send(fixture, .sessionStart)
        agent.send(fixture, .subagentStart, subagent: "r1")
        let copy = try await agent.makeCopy(fixture, name: "agent-r1")
        try fixture.disk.write("feature.txt", "done\n", in: copy.appending(path: "web"))
        await agent.refresh(fixture)

        let rows = fixture.root.agentCopies.agentWorktrees(under: fixture.model.path, tab: nil)
        let row = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(PathKey.normalized(row.path) == PathKey.normalized(copy))
        #expect(row.name == "agent-r1")
        let projects = fixture.root.projects(of: row)
        #expect(projects.map(\.name) == ["api", "web"])
        #expect(projects.map(\.prefix) == ["api/", "web/"])
        #expect(projects.allSatisfy { $0.base == fixture.group.branch })

        let review = fixture.disk.center.store(for: fixture.root)
        review.review(row)
        #expect(
            await eventually { !review.isLoading && review.files.map(\.path) == ["web/feature.txt"] },
            "\(review.files.map(\.path)) \(String(describing: review.loadError))"
        )
        #expect(review.target === row)
    }

    @Test("Clean up counts the copy and removes the copy of every project with its folder; Undo brings them back")
    func cleanUpTakesTheWholeCopy() async throws {
        let fixture = try await agent.fixture()
        let root = fixture.root
        let copy = try await keptCopy(fixture, name: "c1")
        for store in root.members { await store.worktrees.refreshBusy() }

        #expect(root.agentCopies.cleanCopyCount(under: fixture.model.path) == 1)
        let plan = try #require(await root.agentCopies.planCleanup(under: fixture.model.path))
        #expect(plan.going.map(\.copy.folderName) == ["agent-c1"])
        #expect(plan.going.first?.parts.count == 2)
        #expect(plan.staying.isEmpty)
        await root.agentCopies.runCleanup(plan)

        guard case .removedCopies(_, _, false, let undo) = root.notice else {
            Issue.record("expected a removed-copies notice, got \(String(describing: root.notice))")
            return
        }
        #expect(!fixture.disk.exists(copy))
        await root.removals.undoMergedRemoval(undo)
        #expect(fixture.disk.exists(copy.appending(path: "api/shared.txt")))
        #expect(fixture.disk.exists(copy.appending(path: "web/shared.txt")))
    }

    @Test("Delete of the copy takes the copy of every project, its work once confirmed, then its folder; one Undo")
    func deleteTakesTheWholeCopy() async throws {
        let fixture = try await agent.fixture()
        let root = fixture.root
        let copy = try await keptCopy(fixture, name: "d1")
        try fixture.disk.write("feature.txt", "done\n", in: copy.appending(path: "web"))
        await agent.refresh(fixture)
        let row = try #require(root.agentCopies.agentWorktrees(under: fixture.model.path, tab: nil).first)
        #expect(root.agentCopies.isGroupCopy(row))
        let review = fixture.disk.center.store(for: root)

        let facts = try #require(await review.groupFinish.freshGroupCopyDeleteFacts(of: row))

        #expect(facts.removals.map(\.repository) == ["api", "web"])
        guard case .needsConfirmation(let summary) = facts.outcome(for: facts.defaultChoice) else {
            Issue.record("Delete did not ask about web's work: \(facts.outcome(for: facts.defaultChoice))")
            return
        }
        #expect(summary.losesWork)
        // Unconfirmed, nothing goes.
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(fixture.disk.exists(copy.appending(path: "web/feature.txt")))

        var choice = facts.defaultChoice
        choice.confirmedLosingWork = true
        choice.confirmedBusy = true
        await review.groupFinish.runGroupDelete(facts, choice: choice)

        guard case .deleted(_, _, .byUser, _, let undo?)? = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(!fixture.disk.exists(copy))
        #expect(fixture.disk.app.workspaceGroups.all.contains { $0.id == fixture.group.id })
        #expect(fixture.disk.exists(fixture.model.path.appending(path: "api")))
        await review.finish.undoDelete(undo)
        #expect(fixture.disk.exists(copy.appending(path: "api/shared.txt")))
        #expect(fixture.disk.exists(copy.appending(path: "web/feature.txt")))
    }

    @Test("Work in one project's copy keeps the whole copy from Clean up and is named")
    func workKeepsTheWholeCopy() async throws {
        let fixture = try await agent.fixture()
        let root = fixture.root
        let copy = try await keptCopy(fixture, name: "c2")
        try fixture.disk.write("feature.txt", "done\n", in: copy.appending(path: "web"))
        await agent.refresh(fixture)
        for store in root.members { await store.worktrees.refreshBusy() }

        #expect(root.agentCopies.cleanCopyCount(under: fixture.model.path) == 0)
        let plan = try #require(await root.agentCopies.planCleanup(under: fixture.model.path))
        #expect(plan.going.isEmpty)
        #expect(plan.staying.map(\.name) == ["agent-c2"])
        #expect(fixture.disk.exists(copy.appending(path: "api/shared.txt")))
    }
}
