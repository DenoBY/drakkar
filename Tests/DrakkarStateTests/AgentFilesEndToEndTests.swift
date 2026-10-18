import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The app carries a workspace's own agent files into the main checkout when its refreshes find the
/// branch merged, whoever merged it, and shows what it carried or could not.
@Suite("Agent files in the app", .serialized)
@MainActor
struct AgentFilesEndToEndTests {
    private static let skill = ".claude/skills/build/SKILL.md"

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
    }

    /// A repository that keeps `.claude/` out of git with a skill on disk, opened, with one workspace.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".gitignore", ".claude/\n", in: repo)
        try await disk.commitAll("ignore", in: repo)
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\n", in: repo)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        return Fixture(disk: disk, project: project, workspace: workspace)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// Commits a file of the workspace's own and lets the app see it ahead.
    private func commitWork(_ fixture: Fixture) async throws {
        try fixture.disk.write("work.txt", "work\n", in: fixture.workspace.path)
        try await fixture.disk.commitAll("work", in: fixture.workspace.path)
        await refresh(fixture.project)
    }

    private func refresh(_ project: ProjectStore) async {
        await project.refreshGit()
        await project.agentFileCheckTask?.value
    }

    @Test("A workspace merged with git in a terminal carries its skill edit at the next refresh, with a notice")
    func terminalMerge() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\nfrom the workspace\n", in: workspace.path)
        try await commitWork(fixture)
        #expect(workspace.syncsAgentFiles)
        #expect(read(Self.skill, in: repo) == "one\ntwo\nthree\nfour\n")
        #expect(project.agentFilesCarry == nil)

        _ = try await disk.git("merge", "--quiet", "--no-edit", try #require(workspace.branch), in: repo)
        await refresh(project)
        #expect(read(Self.skill, in: repo) == "one\ntwo\nthree\nfour\nfrom the workspace\n")
        let notice = try #require(project.agentFilesCarry)
        #expect(notice.copy == workspace.path)
        #expect(notice.baseName == project.main.name)
        #expect(notice.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(!notice.byUser)
        project.agentFilesCarryShown()
        #expect(project.agentFilesCarry == nil)
    }

    @Test("A conflict shows on the workspace and settles from the store")
    func conflictSettles() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: workspace.path)
        try await commitWork(fixture)
        _ = try await disk.git("merge", "--quiet", "--no-edit", try #require(workspace.branch), in: repo)
        await refresh(project)
        let conflict = AgentFileConflict(path: Self.skill, direction: .toBase, reason: .bothChanged)
        #expect(workspace.agentFileConflicts == [conflict])
        #expect(project.agentFilesCarry?.carry.conflicts == [conflict])
        #expect(read(Self.skill, in: repo) == "one\nmain's\nthree\nfour\n")
        let summary = try #require(await project.agentFilesSummary(of: workspace))
        #expect(summary.conflicts == [conflict])
        let versions = try #require(await project.agentFileVersions(of: Self.skill, in: workspace))
        #expect(versions.base == Data("one\nmain's\nthree\nfour\n".utf8))

        await project.resolveAgentFileConflict(conflict, in: workspace, choice: .useSource)
        #expect(workspace.agentFileConflicts.isEmpty)
        #expect(read(Self.skill, in: repo) == "one\nworkspace's\nthree\nfour\n")
        #expect(project.agentFilesCarry?.byUser == true)
    }

    @Test("Carry now takes the edits without a merge")
    func carryNow() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "carried now\n", in: workspace.path)
        await project.carryAgentFiles(of: workspace, .toBase)
        #expect(read(Self.skill, in: repo) == "carried now\n")
        #expect(project.agentFilesCarry?.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(project.agentFilesCarry?.byUser == true)
    }
}
