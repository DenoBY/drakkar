import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Whether a workspace may be removed now", .serialized, .hangGuard)
@MainActor
struct RemovalHoldTests {
    private struct Fixture {
        let project: ProjectStore
        let workspace: WorkspaceModel
        let review: ReviewStore
    }

    /// A repository opened with one workspace, whose tab holds a shell, and its Review.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        return Fixture(project: project, workspace: workspace, review: disk.center.store(for: project))
    }

    private static let every: RemovalChecks = [
        .reviewBusy, .finishing, .running, .workingAgent, .onlyIdleAgents, .unsaved,
    ]

    @Test("Nothing keeps a workspace where nothing runs, and a check not asked for keeps nothing")
    func nothingKeeps() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        let quiet = Self.every.subtracting(.onlyIdleAgents)
        #expect(project.removals.removalHold(of: workspace, folders: [workspace.path], checking: quiet) == nil)
        project.removals.finishingByUser.insert(PathKey.normalized(workspace.path))
        #expect(
            project.removals.removalHold(of: workspace, folders: [workspace.path], checking: [.running, .unsaved])
                == nil
        )
    }

    @Test("Review busy, then a Merge or removal of it, keep it, each as asked for")
    func reviewAndFinishing() async throws {
        let fixture = try await fixture()
        let (project, workspace, review) = (fixture.project, fixture.workspace, fixture.review)
        project.removals.finishingByUser.insert(PathKey.normalized(workspace.path))
        #expect(project.removals.removalHold(of: workspace, folders: [], checking: Self.every) == .beingFinished)
        review.isRunning = true
        #expect(project.removals.removalHold(of: workspace, folders: [], checking: Self.every) == .reviewBusy)
        #expect(project.removals.removalHold(of: workspace, folders: [], checking: .finishing) == .beingFinished)
        review.isRunning = false
    }

    @Test("A removal, a creation, then a setup in one of its folders keep it under its own reason")
    func running() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        let key = PathKey.normalized(workspace.path)
        let hold = { project.removals.removalHold(of: workspace, folders: [workspace.path], checking: .running) }
        project.setups.runningFull[key] = "make full"
        #expect(hold() == .setupRunning)
        project.creations.pending.append(PendingWorkspace(name: workspace.folderName, agent: .claude))
        #expect(hold() == .beingCreated)
        project.removals.removingWorktrees.insert(key)
        #expect(hold() == .beingDeleted)
        #expect(project.removals.removalHold(of: workspace, folders: [], checking: .running) == nil)
        project.removals.removingWorktrees.remove(key)
        project.creations.pending.removeAll()
        project.setups.runningFull[key] = nil
        #expect(hold() == nil)
    }

    @Test("A project being added keeps only the workspace of several repositories it is added to")
    func addingProject() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        let group = UUID()
        _ = project.groups.startAdding(URL(filePath: "/tmp/added"), to: group)
        #expect(project.removals.removalHold(of: workspace, folders: [], group: group, checking: []) == .addingProject)
        #expect(project.removals.removalHold(of: workspace, folders: [], group: UUID(), checking: []) == nil)
        let quiet = Self.every.subtracting(.onlyIdleAgents)
        #expect(project.removals.removalHold(of: workspace, folders: [], checking: quiet) == nil)
    }

    @Test("A shell in its tab keeps it only where nothing but idle agents may be closed; a working agent it is not")
    func onlyIdleAgents() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        #expect(!project.tabs(for: workspace).isEmpty)
        let folders = [workspace.path]
        #expect(
            project.removals.removalHold(of: workspace, folders: folders, checking: .onlyIdleAgents)
                == .notOnlyIdleAgents
        )
        #expect(project.removals.removalHold(of: workspace, folders: folders, checking: .workingAgent) == nil)
    }

    @Test("Each hold reads as one sentence: naming the workspace to the agent, not under a notice that names it")
    func sentences() {
        #expect(WorkspaceHold.beingCreated.sentence(of: "ws-3") == "ws-3 is still being created.")
        #expect(WorkspaceHold.beingCreated.notice == "It is still being created.")
        #expect(
            WorkspaceHold.setupRunning.sentence(of: "ws-3")
                == "ws-3's setup or teardown is running. Try again once it ends."
        )
        #expect(WorkspaceHold.setupRunning.notice == "Its setup or teardown is running. Try again once it ends.")
        #expect(WorkspaceHold.unsavedFiles(1).sentence(of: "ws-3") == "ws-3 has 1 unsaved file.")
        #expect(WorkspaceHold.unsavedFiles(1).notice == "It has 1 unsaved file.")
        #expect(WorkspaceHold.unsentNotes(2).sentence(of: "ws-3") == "ws-3 has 2 unsent review notes.")
        #expect(WorkspaceHold.openDialog("Merge").sentence(of: "ws-3") == "ws-3 is open in Review's Merge dialog.")
        #expect(WorkspaceHold.openDialog("Merge").notice == "It is open in Review's Merge dialog.")
        #expect(WorkspaceHold.reviewBusy.notice == WorkspaceHold.reviewBusy.sentence(of: "ws-3"))
        #expect(WorkspaceHold.gone.sentence(of: "ws-3") == "ws-3 is gone.")
        #expect(WorkspaceHold.gone.notice == "It is gone.")
    }

    @Test("A refusal from a hold words the notice without the name; one without a hold words it as the agent reads it")
    func refusalNotice() {
        let held = DeleteRefusal(.agentWaitsForWorkspaces(2), of: "ws-3")
        #expect(held.reason == "ws-3's agent is waiting for 2 workspaces.")
        #expect(held.notice == "Its agent is waiting for 2 workspaces.")
        let plain = DeleteRefusal(reason: "ws-3 has no branch checked out.")
        #expect(plain.notice == plain.reason)
    }

    @Test("A refusal written without a hold reads back without one; one with a hold reads back with it")
    func refusalCoding() throws {
        let old = try JSONDecoder().decode(DeleteRefusal.self, from: Data(#"{"reason":"ws-3 is gone."}"#.utf8))
        #expect(old == DeleteRefusal(reason: "ws-3 is gone."))
        let held = DeleteRefusal(.uncommittedFiles(["a.txt"]), of: "ws-3")
        #expect(try JSONDecoder().decode(DeleteRefusal.self, from: JSONEncoder().encode(held)) == held)
    }
}
