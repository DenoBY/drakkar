import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Whether a workspace a project's agent of this Mac creates waits for "Run this setup?": the repository's setup not
/// approved waits; approved, or skipped, it does not; skipped while a question about the same commands is open again,
/// it joins that question.
@Suite("Setup approval of a new workspace", .serialized, .hangGuard)
@MainActor
struct SetupApprovalPinTests {
    private struct Fixture {
        /// Holds the project's folder while the test runs.
        let folder: TempFolder
        let harness: Harness
        let project: ProjectStore
        let tools: DrakkarTools
        let agent: String
        let commands: WorkspaceCommands

        /// The status `create_workspaces` answers for the workspace `name`, and the workspace once it is made.
        ///
        /// The creation is held after its worktree is added until the call answers and `meanwhile` ran: the answer
        /// tells of a creation still under way.
        func create(
            _ name: String,
            meanwhile: () async -> Void = {}
        ) async throws -> (status: JSONValue?, workspace: WorkspaceModel) {
            let before = project.workspaces
            let hold = FakeHold()
            hold.holdNext()
            harness.worktrees.duringCreate.withLock { $0 = { await hold.pass() } }
            let tasks: [String: JSONValue] = ["tasks": [["task": "Do it.", "name": .string(name)]]]
            let result = await tools.call(tool: DrakkarMCPTools.createWorkspaces, arguments: tasks, agentID: agent)
            await meanwhile()
            hold.release()
            #expect(!result.isError, "\(result.text)")
            #expect(await eventually { project.creations.pending.isEmpty })
            let line = result.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            let entries = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)).arrayValue
            let made = try #require(project.workspaces.first { new in !before.contains { $0 === new } })
            return (entries?.first?["status"], made)
        }
    }

    /// A project whose repository's file holds `make up`, which the fake asks approval for.
    private func fixture() async throws -> Fixture {
        let folder = try TempFolder()
        try folder.write(#"{"setup": "make up"}"#, to: ".drakkar/workspace/workspace.json")
        let harness = Harness(root: folder.url)
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        return Fixture(
            folder: folder,
            harness: harness,
            project: project,
            tools: DrakkarTools(app: harness.store),
            agent: pane.agentID,
            commands: commands
        )
    }

    @Test("Not approved: the new workspace waits for Run this setup?")
    func notApproved() async throws {
        let fixture = try await fixture()
        let form = try await fixture.create("form")
        #expect(form.status == "waiting_for_setup_approval")
        #expect(fixture.project.setups.approvals.count == 1)
        #expect(fixture.project.setups.waitsForApproval(form.workspace.path))
    }

    @Test("Approved as it is now: the new workspace does not wait")
    func approved() async throws {
        let fixture = try await fixture()
        fixture.project.updatePreferences { $0.approvedCommands = [fixture.commands] }
        #expect(try await fixture.create("form").status == "setting_up")
    }

    @Test("Run answered while another workspace is created: that one does not ask again, and its setup runs")
    func approvedMeanwhile() async throws {
        let fixture = try await fixture()
        let first = try await fixture.create("first")
        #expect(first.status == "waiting_for_setup_approval")
        let hash = try #require(fixture.project.setups.approval).hash
        let second = try await fixture.create("second") {
            await fixture.project.setups.approveSetup(hash: hash)
        }
        #expect(await eventually { fixture.harness.worktrees.setupRuns.withLock { $0.count } == 2 })
        #expect(fixture.project.setups.approvals.isEmpty)
        #expect(!fixture.project.setups.waitsForApproval(second.workspace.path))
    }

    @Test("Skipped, with no question open: the new workspace neither waits nor asks")
    func skipped() async throws {
        let fixture = try await fixture()
        fixture.project.updatePreferences { $0.skippedCommands = [fixture.commands] }
        let form = try await fixture.create("form")
        #expect(form.status == "setting_up")
        #expect(fixture.project.setups.approvals.isEmpty)
        #expect(!fixture.project.setups.waitsForApproval(form.workspace.path))
    }

    @Test("Skipped while Run setup now asks again about the same commands: the new workspace joins that question")
    func skippedJoinsOpenQuestion() async throws {
        let fixture = try await fixture()
        let (status, first) = try await fixture.create("first")
        #expect(status == "waiting_for_setup_approval")
        fixture.project.setups.skipSetup(hash: try #require(fixture.project.setups.approval).hash)
        #expect(fixture.project.setups.approvals.isEmpty)
        await fixture.project.setups.runSkippedSetup(in: first.path)
        #expect(fixture.project.setups.approvals.count == 1)

        let second = try await fixture.create("second")
        #expect(second.status == "waiting_for_setup_approval")
        #expect(fixture.project.setups.approvals.count == 1)
        #expect(fixture.project.setups.waitsForApproval(second.workspace.path))
    }
}
