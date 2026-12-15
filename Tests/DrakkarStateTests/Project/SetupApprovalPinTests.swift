import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Whether a workspace a project's agent of this Mac creates waits for "Run this setup?": the repository's setup not
/// approved waits; approved, or skipped, it does not; skipped while a question about the same commands is open again,
/// it joins that question.
@Suite("Setup approval of a new workspace", .serialized)
@MainActor
struct SetupApprovalPinTests {
    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let tools: DrakkarTools
        let agent: String
        let commands: WorkspaceCommands

        /// The status `create_workspaces` answers for the workspace `name`, and the workspace once it is made.
        func create(_ name: String) async throws -> (status: JSONValue?, workspace: WorkspaceModel) {
            let before = project.workspaces
            let tasks: [String: JSONValue] = ["tasks": [["task": "Do it.", "name": .string(name)]]]
            let result = await tools.call(tool: DrakkarMCPTools.createWorkspaces, arguments: tasks, agentID: agent)
            #expect(!result.isError, "\(result.text)")
            #expect(await eventually { project.creatingWorkspaces.isEmpty })
            let line = result.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            let entries = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)).arrayValue
            let made = try #require(project.workspaces.first { new in !before.contains { $0 === new } })
            return (entries?.first?["status"], made)
        }
    }

    /// A project whose repository's file holds `make up`, which the fake asks approval for.
    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-approval-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
        let harness = Harness(root: root)
        let project = await harness.open()
        let commands = try #require(project.workspaceSettings().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let pane = try #require(project.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(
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
        #expect(fixture.project.setupApprovals.count == 1)
        #expect(fixture.project.waitsForApproval(form.workspace.path))
    }

    @Test("Approved as it is now: the new workspace does not wait")
    func approved() async throws {
        let fixture = try await fixture()
        fixture.project.updatePreferences { $0.approvedCommands = [fixture.commands] }
        #expect(try await fixture.create("form").status == "setting_up")
    }

    @Test("Skipped, with no question open: the new workspace neither waits nor asks")
    func skipped() async throws {
        let fixture = try await fixture()
        fixture.project.updatePreferences { $0.skippedCommands = [fixture.commands] }
        let form = try await fixture.create("form")
        #expect(form.status == "setting_up")
        #expect(fixture.project.setupApprovals.isEmpty)
        #expect(!fixture.project.waitsForApproval(form.workspace.path))
    }

    @Test("Skipped while Run setup now asks again about the same commands: the new workspace joins that question")
    func skippedJoinsOpenQuestion() async throws {
        let fixture = try await fixture()
        let (status, first) = try await fixture.create("first")
        #expect(status == "waiting_for_setup_approval")
        fixture.project.skipSetup(hash: try #require(fixture.project.setupApproval).hash)
        #expect(fixture.project.setupApprovals.isEmpty)
        await fixture.project.runSkippedSetup(in: first.path)
        #expect(fixture.project.setupApprovals.count == 1)

        let second = try await fixture.create("second")
        #expect(second.status == "waiting_for_setup_approval")
        #expect(fixture.project.setupApprovals.count == 1)
        #expect(fixture.project.waitsForApproval(second.workspace.path))
    }
}
