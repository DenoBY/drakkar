import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Agents' copies in every repository of a linked workspace, made by the real `worktree-create` script
/// with their own agent files, as an earlier Drakkar made them: Delete lists their agent-file edits as it
/// does in a workspace of one repository.
@Suite("Agent files of a linked workspace's copies", .serialized)
@MainActor
struct LinkedAgentCopyFilesTests {
    private static let skill = ".claude/skills/build/SKILL.md"

    private struct Fixture {
        let disk: DiskWorkspaces
        let backend: ProjectStore
        let frontend: ProjectStore
        let scripts: WorktreeHooks.Paths
    }

    /// Two repositories that keep `.claude/` out of git with a skill on disk, and a linked workspace
    /// made from backend.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces(repositories: ["backend", "frontend"])
        for name in ["backend", "frontend"] {
            let repo = disk.repo(name)
            try disk.write(".gitignore", ".claude/\n", in: repo)
            try await disk.commitAll("ignore", in: repo)
            try disk.write(Self.skill, "one\n", in: repo)
        }
        await disk.app.start(launchDirectory: nil)
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"), base: "main")]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        let scripts = try WorktreeHooks.write(
            in: AppSupportFolder(url: disk.base.appending(path: "support", directoryHint: .isDirectory))
        )
        return Fixture(disk: disk, backend: backend, frontend: frontend, scripts: scripts)
    }

    private func member(of project: ProjectStore) throws -> WorkspaceModel {
        try #require(project.workspaces.first { $0.linkID != nil })
    }

    /// Runs the hook as Claude Code does for an agent in `workspace` of `project`, then gives the copy
    /// its own agent files as an earlier Drakkar did, its own branch, so the automatic removal leaves it,
    /// and an edit of the skill.
    private func editedCopy(_ name: String, in workspace: WorkspaceModel, of project: ProjectStore, _ fixture: Fixture)
        async throws -> WorkspaceModel
    {
        let tab = project.addTab(in: workspace.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let session = UUID().uuidString.lowercased()
        // The session runs in the tab: until its turn ends, the copy may be its subagent's and stays.
        fixture.disk.app.handle(HookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": session, "cwd": workspace.path.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        let result = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: fixture.scripts.create.path(percentEncoded: false),
                environment: project.workspaceEnvironment(of: tab),
                input: input,
                timeout: .seconds(30)
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let folder = URL(filePath: result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
        try await fixture.disk.copyAgentFilesAsBefore(into: folder, from: workspace.path)
        try await fixture.disk.git("switch", "--quiet", "-c", "mine-\(name)", in: folder)
        try fixture.disk.write(Self.skill, "one\ntwo\n", in: folder)
        await project.refreshGit()
        let key = PathKey.normalized(folder)
        return try #require(project.agentWorktrees.values.joined().first { PathKey.normalized($0.path) == key })
    }

    @Test("Delete of a copy in the second repository lists its agent-file edits, as in the first")
    func copyInSecondRepository() async throws {
        let fixture = try await fixture()
        for project in [fixture.backend, fixture.frontend] {
            let copy = try await editedCopy("agent-l1", in: try member(of: project), of: project, fixture)
            let review = fixture.disk.center.store(for: project)
            await review.beginDelete(copy)
            let facts = try review.deleteDialog()
            #expect(facts.lostAgentFiles.map(\.paths) == [[Self.skill]], "\(project.project.root.lastPathComponent)")
            review.closeDialog()
        }
    }

    @Test("Delete both lists the agent-file edits of the copies in every repository")
    func deleteBothListsEveryRepository() async throws {
        let fixture = try await fixture()
        let primary = try member(of: fixture.backend)
        let own = try await editedCopy("agent-l2", in: primary, of: fixture.backend, fixture)
        let other = try await editedCopy(
            "agent-l3",
            in: try member(of: fixture.frontend),
            of: fixture.frontend,
            fixture
        )
        let review = fixture.disk.center.store(for: fixture.backend)

        await review.beginDelete(primary)
        let facts = try review.deleteDialog()
        #expect(
            Set(facts.lostAgentFiles.map { PathKey.normalized($0.worktree) }) == [
                PathKey.normalized(own.path), PathKey.normalized(other.path),
            ]
        )
        #expect(facts.lostAgentFiles.map(\.paths) == [[Self.skill], [Self.skill]])
        let names = facts.lostAgentFiles.map(\.summary)
        #expect(names.contains("1 synced file in agent-l3 not carried to \(primary.name) in frontend"), "\(names)")
        #expect(!facts.defaultChoice.confirmedLosingWork)

        await review.runLinkedDelete(.deleteBoth, choice: facts.defaultChoice)
        #expect(fixture.disk.exists(other.path))
        #expect(fixture.disk.exists(primary.path))

        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.runLinkedDelete(.deleteBoth, choice: choice)
        #expect(!fixture.disk.exists(other.path))
        #expect(!fixture.disk.exists(primary.path))
    }

    @Test("Delete both reads the agent-file edits of a closed project's copies from their folders")
    func deleteBothReadsClosedProject() async throws {
        let fixture = try await fixture()
        let primary = try member(of: fixture.backend)
        let other = try await editedCopy(
            "agent-l4",
            in: try member(of: fixture.frontend),
            of: fixture.frontend,
            fixture
        )
        fixture.disk.app.closeProject(fixture.frontend)
        let review = fixture.disk.center.store(for: fixture.backend)

        await review.beginDelete(primary)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map { PathKey.normalized($0.worktree) } == [PathKey.normalized(other.path)])
        #expect(
            facts.lostAgentFiles.map(\.summary) == [
                "1 synced file in agent-l4 not carried to \(primary.name) in frontend"
            ]
        )
        await review.runLinkedDelete(.deleteBoth, choice: facts.defaultChoice)
        #expect(fixture.disk.exists(other.path))
        #expect(fixture.disk.exists(primary.path))
    }

    @Test("Merge with Delete of a linked workspace is not kept by agent-file edits in the other repository")
    func mergeAndDeleteLooksAtItsOwnRepository() async throws {
        let fixture = try await fixture()
        let primary = try member(of: fixture.backend)
        let other = try await editedCopy(
            "agent-l5",
            in: try member(of: fixture.frontend),
            of: fixture.frontend,
            fixture
        )
        try fixture.disk.write("work.txt", "work\n", in: primary.path)
        try await fixture.disk.commitAll("work", in: primary.path)
        await fixture.backend.refreshGit()
        let review = fixture.disk.center.store(for: fixture.backend)

        await review.beginMerge(primary)
        await review.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!fixture.disk.exists(primary.path), "\(String(describing: review.notice))")
        #expect(fixture.disk.exists(other.path))
    }
}
