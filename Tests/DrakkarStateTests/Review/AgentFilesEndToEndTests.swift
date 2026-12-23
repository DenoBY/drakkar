import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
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
        await project.agentCopies.agentFileCheckTask?.value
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
        #expect(notice.baseName == project.mainName)
        #expect(notice.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(!notice.byUser)
        project.takeAgentFilesCarry()
        #expect(project.agentFilesCarry == nil)
    }

    @Test("A refresh while a Merge or removal holds the workspace checks it once the hold ends without a carry")
    func heldCheckRunsOnRelease() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\nfrom the workspace\n", in: workspace.path)
        try await commitWork(fixture)
        let key = PathKey.normalized(workspace.path)
        project.removals.finishingByUser.insert(key)

        _ = try await disk.git("merge", "--quiet", "--no-edit", try #require(workspace.branch), in: repo)
        await refresh(project)
        #expect(read(Self.skill, in: repo) == "one\ntwo\nthree\nfour\n")
        // Ends as Abort or a refused merge do: the hold goes, nothing was carried.
        project.removals.finishingByUser.remove(key)
        await project.agentCopies.agentFileCheckTask?.value
        #expect(read(Self.skill, in: repo) == "one\ntwo\nthree\nfour\nfrom the workspace\n")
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
        guard case .read(let summary) = await project.agentCopies.agentFilesSummary(of: workspace) else {
            Issue.record("the agent files were not read")
            return
        }
        #expect(summary.conflicts == [conflict])
        let versions = try #require(await project.agentCopies.agentFileVersions(of: Self.skill, in: workspace))
        #expect(versions.base == Data("one\nmain's\nthree\nfour\n".utf8))
    }

    @Test("Carry now takes the edits without a merge")
    func carryNow() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "carried now\n", in: workspace.path)
        await project.agentCopies.carryAgentFiles(of: workspace, .toBase)
        #expect(read(Self.skill, in: repo) == "carried now\n")
        #expect(project.agentFilesCarry?.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(project.agentFilesCarry?.byUser == true)
    }

    // MARK: - Removals as before

    @Test("Merge with Delete carries the skill edit before the folder goes, and still deletes")
    func mergeAndDeleteCarries() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let path = workspace.path
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\nmerged\n", in: path)
        try await commitWork(fixture)
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(path))
        #expect(read(Self.skill, in: disk.repo()) == "one\ntwo\nthree\nfour\nmerged\n")
    }

    @Test("Merge checks agent files first: one both sides changed in the same lines stops it, listed as an agent file")
    func mergeStopsOnAgentFileConflict() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let path = workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: disk.repo())
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try await commitWork(fixture)
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        guard case .conflict(let facts) = review.dialog else {
            Issue.record("expected Can't merge cleanly, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.files == [ConflictFile(path: Self.skill, conflicts: 1, isAgentFile: true)])
        #expect(disk.exists(path))
        #expect(!disk.exists(disk.repo().appending(path: "work.txt")))
        #expect(read(Self.skill, in: disk.repo()) == "one\nmain's\nthree\nfour\n")
    }

    @Test("Ask claude to resolve writes main's lines into the synced file between markers, then sends the prompt")
    func askToResolveMarksFirst() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let path = workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: disk.repo())
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try await commitWork(fixture)
        let agent = try #require(
            project.tabState.addTab(in: path, kind: .claude, start: .new(sessionID: UUID())).agentPane
        )
        #expect(await eventually { agent.command != nil })
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(read(Self.skill, in: path) == "one\nworkspace's\nthree\nfour\n")
        var sent: [(prompt: String, file: String?)] = []
        disk.terminals.send = { prompt, pane in
            #expect(pane === agent)
            sent.append((prompt, self.read(Self.skill, in: path)))
            return true
        }

        await review.askAgentToResolve()
        let first = try #require(sent.first)
        #expect(sent.count == 1)
        let file = try #require(first.file)
        #expect(file.contains("<<<<<<<") && file.contains("main's") && file.contains("workspace's"))
        let marked = WorkspaceEnvironment.path(of: path.appending(path: Self.skill))
        #expect(first.prompt.contains("in the synced files \(Self.skill). Drakkar wrote main's lines"))
        #expect(first.prompt.contains("between conflict markers: \(marked)."))
        #expect(!first.prompt.contains("commit the merge"))
        #expect(review.dialog == nil)
        #expect(read(Self.skill, in: disk.repo()) == "one\nmain's\nthree\nfour\n")
    }

    // MARK: - Review

    /// Shows the changes of `workspace` in the panel and waits for them, agent files among them.
    private func review(_ workspace: WorkspaceModel, in fixture: Fixture) async -> ReviewStore {
        // Review lists SYNCED FILES only once the project's check found the workspace syncing them; under a parallel
        // run that check could still be on its way.
        await refresh(fixture.project)
        let review = fixture.disk.center.store(for: fixture.project)
        review.pick(workspace)
        _ = await eventually { review.target === workspace && !review.isLoading }
        return review
    }

    @Test("Review of a workspace lists its changed agent files with a diff against the agreed version; main has none")
    func reviewListsAgentFiles() async throws {
        let fixture = try await fixture()
        try fixture.disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: fixture.workspace.path)
        await refresh(fixture.project)
        let review = await review(fixture.workspace, in: fixture)
        #expect(review.agentFiles.files.map(\.path) == [Self.skill])
        #expect(review.agentFiles.files.first?.additions == 1)
        #expect(review.agentFiles.baseName == fixture.project.mainName)
        #expect(review.files.isEmpty)
        // Nothing else changed: SYNCED FILES is open.
        #expect(review.changes?.isAgentFilesOpen == true)
        review.select(Self.skill)
        #expect(review.selection?.file.path == Self.skill)
        #expect(review.selection?.diff.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text) == ["five"])
        #expect(review.agentFiles.conflicts.isEmpty)

        review.pick(fixture.project.main)
        _ = await eventually { review.target === fixture.project.main && !review.isLoading }
        #expect(review.agentFiles.files.isEmpty)
    }

    @Test("Beside code changes SYNCED FILES starts closed, a pick opens it, and the copy keeps it open or closed")
    func agentFilesFold() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        try fixture.disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: workspace.path)
        try await commitWork(fixture)
        let review = await review(workspace, in: fixture)
        #expect(review.agentFiles.files.map(\.path) == [Self.skill])
        #expect(review.changes?.isAgentFilesOpen == false)
        #expect(review.changes?.shownFiles.map(\.path) == ["work.txt"])

        review.select(Self.skill)
        #expect(review.changes?.isAgentFilesOpen == true)
        #expect(review.selection?.file.path == Self.skill)

        // Closed over the shown agent file: a reload keeps it closed and the file in its tab.
        review.changes?.setAgentFilesOpen(false)
        review.reload()
        #expect(await eventually { !review.isLoading })
        #expect(review.selection?.file.path == Self.skill)
        #expect(review.changes?.isAgentFilesOpen == false)

        review.changes?.setAgentFilesOpen(true)
        review.pick(project.main)
        _ = await eventually { review.target === project.main && !review.isLoading }
        review.pick(workspace)
        _ = await eventually { review.target === workspace && !review.isLoading }
        #expect(review.changes?.isAgentFilesOpen == true)
    }

    /// Spoils the agent files record of `workspace`, so its comparison cannot read it, and lets the app
    /// check it: a record it cannot read keeps the workspace synced.
    private func spoilRecord(of workspace: WorkspaceModel, in fixture: Fixture) async throws {
        let gitdir = try await fixture.disk.git("rev-parse", "--absolute-git-dir", in: workspace.path)
        let file = URL(filePath: gitdir).appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        try Data("garbage".utf8).write(to: file)
        await refresh(fixture.project)
        #expect(workspace.syncsAgentFiles)
    }

    private func setPermissions(_ permissions: Int, of path: String, in folder: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: folder.appending(path: path).path(percentEncoded: false)
        )
    }

    @Test("Agent files that could not be compared show a section without files, with why")
    func reviewShowsFailedComparison() async throws {
        let fixture = try await fixture()
        try fixture.disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: fixture.workspace.path)
        try await spoilRecord(of: fixture.workspace, in: fixture)
        let review = await review(fixture.workspace, in: fixture)
        #expect(review.agentFiles.files.isEmpty)
        #expect(review.agentFiles.failure == "its synced files record could not be read")
        #expect(review.agentFiles != ReviewAgentFiles())
    }

    @Test("A failed comparison goes with its workspace: main shows no SYNCED FILES")
    func failedComparisonGoesOnMain() async throws {
        let fixture = try await fixture()
        try await spoilRecord(of: fixture.workspace, in: fixture)
        let review = await review(fixture.workspace, in: fixture)
        #expect(review.agentFiles.failure != nil)

        review.pick(fixture.project.main)
        _ = await eventually { review.target === fixture.project.main && !review.isLoading }
        #expect(review.agentFiles == ReviewAgentFiles())
    }

    @Test("A workspace without synced agent files shows no SYNCED FILES")
    func notSyncedHasNoSection() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        review.pick(workspace)
        _ = await eventually { review.target === workspace && !review.isLoading }
        #expect(review.agentFiles == ReviewAgentFiles())
        #expect(await review.changes?.readAgentFiles() == nil)
    }

    @Test("An agent file the workspace cannot read is listed once, without a diff, beside the ones it reads")
    func reviewListsUnreadableFiles() async throws {
        let fixture = try await fixture()
        let (disk, workspace) = (fixture.disk, fixture.workspace)
        let agent = ".claude/agents/reviewer.md"
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: workspace.path)
        try disk.write(agent, "reviewer\n", in: workspace.path)
        try setPermissions(0, of: agent, in: workspace.path)
        defer { try? setPermissions(0o644, of: agent, in: workspace.path) }
        let review = await review(workspace, in: fixture)
        #expect(Set(review.agentFiles.files.map(\.path)) == [Self.skill, agent])
        #expect(review.agentFiles.unreadable == [agent])
        #expect(review.agentFiles.failure == nil)
        let row = try #require(review.agentFiles.file(agent))
        #expect(row.kind == .modified && row.additions == 0 && row.deletions == 0)
        #expect(review.agentFiles.file(Self.skill)?.additions == 1)
    }

    @Test("Picking an unreadable agent file empties the diff instead of keeping the file shown before")
    func unreadableFileEmptiesDiff() async throws {
        let fixture = try await fixture()
        let (disk, workspace) = (fixture.disk, fixture.workspace)
        let agent = ".claude/agents/reviewer.md"
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: workspace.path)
        try disk.write(agent, "reviewer\n", in: workspace.path)
        try setPermissions(0, of: agent, in: workspace.path)
        defer { try? setPermissions(0o644, of: agent, in: workspace.path) }
        let review = await review(workspace, in: fixture)
        review.select(Self.skill)
        #expect(review.selection?.file.path == Self.skill)

        review.select(agent)
        #expect(review.selection == nil)
    }

    // MARK: - workspace_info

    /// What `workspace_info` answers the shell pane of `workspace`, or of a new one in main.
    private func workspaceInfo(of workspace: WorkspaceModel, in disk: DiskWorkspaces, project: ProjectStore)
        async throws -> JSONValue
    {
        let pane =
            workspace.isMain
            ? project.tabState.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first
            : project.tabs(for: workspace).flatMap(\.orderedPanes).first
        let agent = try #require(pane?.agentID)
        let broker = AgentWorkspaceBroker(app: disk.app)
        let result = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent)
        #expect(!result.isError)
        return try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
    }

    @Test("A record that cannot be read keeps the base last read of it, and Carry now says it could not be read")
    func unreadRecordKeepsLastRead() async throws {
        let fixture = try await fixture()
        let (project, workspace) = (fixture.project, fixture.workspace)
        try await moveRecordElsewhere(fixture)
        await refresh(project)
        #expect(workspace.agentFilesElsewhere)

        try await spoilRecord(of: workspace, in: fixture)
        #expect(workspace.agentFilesElsewhere)
        #expect(await project.agentCopies.carryAgentFiles(of: workspace, .toBase) == nil)
        #expect(
            project.notice
                == .failure(
                    title: "Synced files of \(workspace.name) not carried",
                    detail: "its synced files record could not be read"
                )
        )
    }

    @Test("workspace_info gives each agent file a side could not read with its side, absolute path and why")
    func workspaceInfoNamesUnreadableFiles() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let agent = ".claude/agents/reviewer.md"
        try disk.write(agent, "reviewer\n", in: workspace.path)
        try setPermissions(0, of: agent, in: workspace.path)
        defer { try? setPermissions(0o644, of: agent, in: workspace.path) }
        try setPermissions(0, of: Self.skill, in: disk.repo())
        defer { try? setPermissions(0o644, of: Self.skill, in: disk.repo()) }
        await refresh(project)
        #expect(workspace.syncsAgentFiles)

        let info = try await workspaceInfo(of: workspace, in: disk, project: project)
        #expect(
            info["synced_files_unreadable"] == [
                [
                    "side": "workspace",
                    "path": .string(WorkspaceEnvironment.path(of: workspace.path.appending(path: agent))),
                    "reason": "Permission denied",
                ],
                [
                    "side": "base",
                    "path": .string(WorkspaceEnvironment.path(of: disk.repo().appending(path: Self.skill))),
                    "reason": "Permission denied",
                ],
            ]
        )
        #expect(info["synced_files"] == nil)
        let main = try await workspaceInfo(of: project.main, in: disk, project: project)
        #expect(main["synced_files_unreadable"] == nil && main["synced_files"] == nil)
    }

    @Test("workspace_info says why agent files that could not be compared were not read")
    func workspaceInfoTellsFailedComparison() async throws {
        let fixture = try await fixture()
        await refresh(fixture.project)
        #expect(fixture.workspace.syncsAgentFiles)
        try await spoilRecord(of: fixture.workspace, in: fixture)

        let info = try await workspaceInfo(of: fixture.workspace, in: fixture.disk, project: fixture.project)
        #expect(info["synced_files"] == "could not be read — its synced files record could not be read")
        #expect(info["synced_files_unreadable"] == nil)
    }

    @Test("workspace_info says nothing of agent files that were all read or are gone from sync")
    func workspaceInfoQuietWhenRead() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        try disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: workspace.path)
        await refresh(project)
        #expect(workspace.syncsAgentFiles)
        let read = try await workspaceInfo(of: workspace, in: disk, project: project)
        #expect(read["synced_files_unreadable"] == nil && read["synced_files"] == nil)

        let gitdir = try await disk.git("rev-parse", "--absolute-git-dir", in: workspace.path)
        try FileManager.default.removeItem(at: URL(filePath: gitdir).appending(path: AgentFilesRecord.folderName))
        #expect(await project.agentCopies.agentFilesSummary(of: workspace) == .notSynced)
        let gone = try await workspaceInfo(of: workspace, in: disk, project: project)
        #expect(gone["synced_files_unreadable"] == nil && gone["synced_files"] == nil)
    }

    @Test("workspace_info says nothing of agent files in a workspace that does not sync them")
    func workspaceInfoQuietWithoutSync() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        #expect(!workspace.syncsAgentFiles)
        let info = try await workspaceInfo(of: workspace, in: disk, project: project)
        #expect(info["workspace"] != nil)
        #expect(info["synced_files_unreadable"] == nil && info["synced_files"] == nil)
    }

    @Test("Merge counts the agent files it carried in its notice, with no notice of their own")
    func mergeCountsAgentFiles() async throws {
        let fixture = try await fixture()
        try fixture.disk.write(Self.skill, "one\ntwo\nthree\nfour\nmerged\n", in: fixture.workspace.path)
        try await commitWork(fixture)
        let review = fixture.disk.center.store(for: fixture.project)
        await review.finish.beginMerge(fixture.workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        guard case .merged(_, _, _, _, _, _, _, let agentFiles, _, _) = review.notice else {
            Issue.record("expected the merged notice, got \(String(describing: review.notice))")
            return
        }
        #expect(agentFiles == 1)
        #expect(fixture.project.agentFilesCarry == nil)
        #expect(read(Self.skill, in: fixture.disk.repo()) == "one\ntwo\nthree\nfour\nmerged\n")
    }

    @Test(
        "A file not carried after a merge outside Drakkar: Update project brings main's lines in with markers, Carry then takes it"
    )
    func conflictUpdateThenCarry() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: workspace.path)
        try await commitWork(fixture)
        _ = try await disk.git("merge", "--quiet", "--no-edit", try #require(workspace.branch), in: repo)
        await refresh(project)
        let review = await review(workspace, in: fixture)
        #expect(review.agentFiles.files.first?.kind == .conflicted)
        review.select(Self.skill)
        let conflict = try #require(review.agentFiles.conflicts[Self.skill])
        #expect(
            AgentFileWording.notCarried(conflict, base: review.agentFiles.baseName).text
                == "Not carried: \(project.mainName) changed the same lines of \(Self.skill)"
        )

        await review.bringBase(into: conflict, of: try #require(review.changes))
        let joined = try #require(read(Self.skill, in: workspace.path))
        #expect(joined.contains("<<<<<<<") && joined.contains("main's") && joined.contains("workspace's"))
        #expect(workspace.agentFileConflicts.isEmpty)

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: workspace.path)
        await review.carryAgentFiles()
        #expect(read(Self.skill, in: repo) == "one\nboth\nthree\nfour\n")
        #expect(project.agentFilesCarry?.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
    }

    @Test("Main merged into the workspace brings main's agent-file lines in, the ones both changed between markers")
    func baseMergedIntoCopyJoinsWithMarkers() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: workspace.path)
        try disk.write("main.txt", "main\n", in: repo)
        try await disk.commitAll("main work", in: repo)
        try await commitWork(fixture)
        _ = try await disk.git("merge", "--quiet", "--no-edit", project.mainName, in: workspace.path)
        await refresh(project)
        let joined = try #require(read(Self.skill, in: workspace.path))
        #expect(joined.contains("<<<<<<<") && joined.contains("main's") && joined.contains("workspace's"))
        #expect(workspace.agentFileConflicts.isEmpty)
        #expect(read(Self.skill, in: repo) == "one\nmain's\nthree\nfour\n")
    }

    @Test("Merged into main in a terminal with main's lines still between markers, the skill stays out of main")
    func markersStayOutOfMain() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: workspace.path)
        try disk.write("main.txt", "main\n", in: repo)
        try await disk.commitAll("main work", in: repo)
        try await commitWork(fixture)
        _ = try await disk.git("merge", "--quiet", "--no-edit", project.mainName, in: workspace.path)
        await refresh(project)
        #expect(read(Self.skill, in: workspace.path)?.contains("<<<<<<<") == true)

        _ = try await disk.git("merge", "--quiet", "--no-edit", try #require(workspace.branch), in: repo)
        await refresh(project)
        let conflict = AgentFileConflict(path: Self.skill, direction: .toBase, reason: .markers)
        #expect(read(Self.skill, in: repo) == "one\nmain's\nthree\nfour\n")
        #expect(workspace.agentFileConflicts == [conflict])
        #expect(project.agentFilesCarry?.carry.conflicts == [conflict])
        #expect(
            AgentFileWording.notCarriedLine(conflict, base: project.mainName)
                == "SKILL.md not carried: it still has conflict markers"
        )

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: workspace.path)
        await project.agentCopies.carryAgentFiles(of: workspace, .toBase)
        #expect(workspace.agentFileConflicts.isEmpty)
        #expect(read(Self.skill, in: repo) == "one\nboth\nthree\nfour\n")
    }

    @Test("Delete of an unmerged workspace lists its agent-file edits and goes only with the tick, main untouched")
    func deleteUnmergedAsksForAgentFiles() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let path = workspace.path
        try disk.write(Self.skill, "unmerged\n", in: path)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.map(\.summary) == ["1 synced file not carried to main"])
        #expect(facts.lostAgentFiles.map(\.paths) == [[Self.skill]])
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(disk.exists(path))
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(path))
        #expect(read(Self.skill, in: disk.repo()) == "one\ntwo\nthree\nfour\n")
    }

    @Test("Delete of a workspace without agent-file edits asks nothing about them, as before")
    func deleteWithoutAgentFileEdits() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.lostAgentFiles.isEmpty)
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!disk.exists(workspace.path))
    }

    /// Points the record of the workspace's agent files at another base, as when its parent went away.
    private func moveRecordElsewhere(_ fixture: Fixture) async throws {
        let gitdir = try await fixture.disk.git("rev-parse", "--absolute-git-dir", in: fixture.workspace.path)
        let file = URL(filePath: gitdir.trimmingCharacters(in: .whitespacesAndNewlines))
            .appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        var record = try JSONDecoder().decode(AgentFilesRecord.self, from: Data(contentsOf: file))
        // A folder with the files as they were: Merge then finds nothing both sides changed.
        let other = fixture.disk.base.appending(path: "other-parent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: other.appending(path: Self.skill).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fixture.disk.write(Self.skill, "one\ntwo\nthree\nfour\n", in: other)
        record.base = other.path(percentEncoded: false)
        try JSONEncoder().encode(record).write(to: file)
    }

    @Test("Agent-file edits made from a base it no longer merges into go nowhere: Delete lists them, Merge keeps it")
    func agentFilesElsewhereKept() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        try disk.write(Self.skill, "elsewhere\n", in: workspace.path)
        try await moveRecordElsewhere(fixture)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        #expect(try review.deleteDialog().lostAgentFiles.map(\.paths) == [[Self.skill]])
        #expect(workspace.agentFilesElsewhere)
        review.closeDialog()

        try await commitWork(fixture)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(disk.exists(workspace.path), "\(String(describing: review.notice))")
        #expect(disk.exists(disk.repo().appending(path: "work.txt")))
        #expect(read(Self.skill, in: disk.repo()) == "one\ntwo\nthree\nfour\n")
    }

    @Test("Open in Review on an agent file of the workspace the panel shows opens it in the preview tab")
    func reviewFileOfShownWorkspace() async throws {
        let fixture = try await fixture()
        let workspace = fixture.workspace
        try fixture.disk.write(Self.skill, "one\ntwo\nthree\nfour\nfive\n", in: workspace.path)
        try fixture.disk.write("notes.txt", "notes\n", in: workspace.path)
        await refresh(fixture.project)
        let review = await review(workspace, in: fixture)
        review.select("notes.txt")
        _ = await eventually { review.selection?.file.path == "notes.txt" }
        #expect(review.selection?.file.path == "notes.txt")

        review.review(workspace, file: Self.skill)
        #expect(review.selection?.file.path == Self.skill)
    }

    @Test("Merge with Delete keeps the workspace when its agent files cannot be read, and says so")
    func mergeAndDeleteKeepsUnreadAgentFiles() async throws {
        let fixture = try await fixture()
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let path = workspace.path
        try await commitWork(fixture)
        let skills = path.appending(path: ".claude/skills/build", directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: skills.path(percentEncoded: false))
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: skills.path(percentEncoded: false)
        )
        #expect(disk.exists(path))
        #expect(disk.exists(disk.repo().appending(path: "work.txt")))
        #expect(
            review.notice
                == .keptAgentFiles(
                    title: "Merged; \(workspace.name) kept",
                    detail: "Synced files could not be read.",
                    workspace: workspace.path,
                    file: nil
                )
        )
    }

    @Test("A project without agent files gets workspaces with nothing of them, as before")
    func projectWithoutAgentFiles() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        #expect(!workspace.syncsAgentFiles)
        let gitdir = try await disk.git("rev-parse", "--absolute-git-dir", in: workspace.path)
        #expect(!disk.exists(URL(filePath: gitdir).appending(path: AgentFilesRecord.folderName)))
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(workspace.path))
    }
}
