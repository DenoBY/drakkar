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
        #expect(project.removalHold(of: workspace, folders: [workspace.path], checking: quiet) == nil)
        project.finishingByUser.insert(PathKey.normalized(workspace.path))
        #expect(project.removalHold(of: workspace, folders: [workspace.path], checking: [.running, .unsaved]) == nil)
    }

    @Test("Review busy, then a Merge or removal of it, keep it, each as asked for")
    func reviewAndFinishing() async throws {
        let fixture = try await fixture()
        let (project, workspace, review) = (fixture.project, fixture.workspace, fixture.review)
        project.finishingByUser.insert(PathKey.normalized(workspace.path))
        #expect(project.removalHold(of: workspace, folders: [], checking: Self.every) == .beingFinished)
        review.isRunning = true
        #expect(project.removalHold(of: workspace, folders: [], checking: Self.every) == .reviewBusy)
        #expect(project.removalHold(of: workspace, folders: [], checking: .finishing) == .beingFinished)
        review.isRunning = false
    }

    @Test("A removal, a creation, then a setup in one of its folders keep it under its own reason")
    func running() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        let key = PathKey.normalized(workspace.path)
        let hold = { project.removalHold(of: workspace, folders: [workspace.path], checking: .running) }
        project.runningFullSetups[key] = "make full"
        #expect(hold() == .setupRunning)
        project.creatingWorkspaces.append(PendingWorkspace(name: workspace.folderName, agent: .claude))
        #expect(hold() == .beingCreated)
        project.removingWorktrees.insert(key)
        #expect(hold() == .beingDeleted)
        #expect(project.removalHold(of: workspace, folders: [], checking: .running) == nil)
        project.removingWorktrees.remove(key)
        project.creatingWorkspaces.removeAll()
        project.runningFullSetups[key] = nil
        #expect(hold() == nil)
    }

    @Test("A project being added keeps only the workspace of several repositories it is added to")
    func addingProject() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        let group = UUID()
        project.addingProjects.insert("\(group.uuidString) /tmp/added")
        #expect(project.removalHold(of: workspace, folders: [], group: group, checking: []) == .addingProject)
        #expect(project.removalHold(of: workspace, folders: [], group: UUID(), checking: []) == nil)
        let quiet = Self.every.subtracting(.onlyIdleAgents)
        #expect(project.removalHold(of: workspace, folders: [], checking: quiet) == nil)
    }

    @Test("A shell in its tab keeps it only where nothing but idle agents may be closed; a working agent it is not")
    func onlyIdleAgents() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        #expect(!project.tabs(for: workspace).isEmpty)
        let folders = [workspace.path]
        #expect(project.removalHold(of: workspace, folders: folders, checking: .onlyIdleAgents) == .notOnlyIdleAgents)
        #expect(project.removalHold(of: workspace, folders: folders, checking: .workingAgent) == nil)
    }

    @Test("Each hold reads as one sentence that names the workspace, the same for the user and the agent")
    func sentences() {
        #expect(WorkspaceHold.beingCreated.sentence(of: "ws-3") == "ws-3 is still being created.")
        #expect(
            WorkspaceHold.setupRunning.sentence(of: "ws-3")
                == "ws-3's setup or teardown is running. Try again once it ends."
        )
        #expect(WorkspaceHold.unsavedFiles(1).sentence(of: "ws-3") == "ws-3 has 1 unsaved file.")
        #expect(WorkspaceHold.unsentNotes(2).sentence(of: "ws-3") == "ws-3 has 2 unsent review notes.")
        #expect(WorkspaceHold.openDialog("Merge").sentence(of: "ws-3") == "ws-3 is open in Review's Merge dialog.")
    }
}
