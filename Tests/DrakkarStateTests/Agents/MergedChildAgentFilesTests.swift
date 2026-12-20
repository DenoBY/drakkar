import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// An agent's child workspace with agent files of its own: Drakkar removes it once merged only when its
/// edits reached the parent, and a child whose parent went away merges into its new target with them.
@Suite("Agent files of merged children", .serialized, .hangGuard)
@MainActor
struct MergedChildAgentFilesTests {
    private static let skill = ".claude/skills/build/SKILL.md"
    private static let agreed = "one\ntwo\nthree\nfour\n"

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let parent: WorkspaceModel
        let child: WorkspaceModel
    }

    /// A repository that keeps `.claude/` out of git with a skill on disk, a parent workspace and its
    /// child `form`, made by the parent's agent.
    ///
    /// With `parentLink`, the parent's `.claude` is kept in another folder behind a link before the child is made: the
    /// child copies the files through it, without a record.
    private func fixture(parentLink: Bool = false) async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        // A link is no folder: only `.claude` without the slash hides it.
        try disk.write(".gitignore", parentLink ? ".claude\n" : ".claude/\n", in: repo)
        try await disk.commitAll("ignore", in: repo)
        try disk.write(Self.skill, Self.agreed, in: repo)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        try disk.write("redirect.txt", "parent work\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        if parentLink {
            let claude = parent.path.appending(path: ".claude").path(percentEncoded: false)
            let elsewhere = disk.base.appending(path: "parent-claude").path(percentEncoded: false)
            try FileManager.default.moveItem(atPath: claude, toPath: elsewhere)
            try FileManager.default.createSymbolicLink(atPath: claude, withDestinationPath: elsewhere)
        }
        let pane = try #require(project.tabState.addTab(in: parent.path, kind: .shell, start: nil).orderedPanes.first)
        let task: JSONValue = ["task": "Do form", "name": "form", "type": "feature"]
        let result = await AgentWorkspaceBroker(app: disk.app)
            .call(tool: DrakkarMCPTools.createWorkspaces, arguments: ["tasks": [task]], agentID: pane.agentID)
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { project.creations.pending.isEmpty })
        let child = try #require(project.workspaces.first { $0.name == "form" })
        #expect(read(Self.skill, in: child.path) == Self.agreed)
        let record = await AgentFilesSync(git: disk.client).record(of: child.path)
        if parentLink {
            #expect(record == nil, "a root that is a link in the base is copied without a record")
        } else {
            let record = try #require(record, "the child's synced files have no record: its edits would go with it")
            #expect(PathKey.real(record.base) == PathKey.real(standardizing: parent.path))
        }
        return Fixture(disk: disk, project: project, parent: parent, child: child)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// Commits in the child, merges its branch into the parent with git, as the parent's agent does, and
    /// stops the child's agent; returns once Drakkar checked it.
    private func mergeAndStop(_ fixture: Fixture) async throws {
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        let branch = try #require(child.branch)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", branch, in: fixture.parent.path)
        let pane = try #require(project.tabs(for: child).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        await settle(project)
    }

    private func settle(_ project: ProjectStore) async {
        await project.refreshGit()
        await project.agentCopies.agentFileCheckTask?.value
        await project.removals.mergeCheckTask?.value
    }

    private func isListed(_ child: WorkspaceModel, in project: ProjectStore) -> Bool {
        project.workspaces.contains { $0 === child }
    }

    // MARK: - Removal of a merged child

    @Test("A merged child whose skill edit reached the parent is removed, the edit in the parent")
    func carriedEditGoes() async throws {
        let fixture = try await fixture()
        try fixture.disk.write(Self.skill, Self.agreed + "from the child\n", in: fixture.child.path)
        try await mergeAndStop(fixture)
        #expect(await eventually { !isListed(fixture.child, in: fixture.project) })
        #expect(read(Self.skill, in: fixture.parent.path) == Self.agreed + "from the child\n")
    }

    @Test("A merged child whose skill edit conflicts with the parent's stays, merged, with the conflict")
    func conflictKeepsChild() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        try disk.write(Self.skill, "one\nparent's\nthree\nfour\n", in: fixture.parent.path)
        try disk.write(Self.skill, "one\nchild's\nthree\nfour\n", in: child.path)
        try await mergeAndStop(fixture)
        await settle(project)
        #expect(child.mergedTip != nil)
        #expect(isListed(child, in: project), "\(String(describing: project.notice))")
        #expect(disk.exists(child.path))
        #expect(child.agentFileConflicts.map(\.path) == [Self.skill])
        #expect(read(Self.skill, in: child.path) == "one\nchild's\nthree\nfour\n")
        #expect(child.notCarried?.edits == .files([Self.skill]))
        #expect(project.rowNote(for: child) == "merged · 1 file not carried")
        #expect(project.rowTip(for: child) == "1 synced file not carried to \(fixture.parent.name)")
    }

    @Test("A merged child whose agent files cannot be read stays")
    func unreadableKeepsChild() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        let skills = child.path.appending(path: ".claude/skills/build", directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: skills.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: skills.path(percentEncoded: false)
            )
        }
        try await mergeAndStop(fixture)
        await settle(project)
        #expect(child.mergedTip != nil)
        #expect(isListed(child, in: project), "\(String(describing: project.notice))")
        #expect(disk.exists(child.path))
        // Kept for files it could not count: the row says merged alone.
        #expect(child.notCarried?.edits == .unreadable)
        #expect(project.rowNote(for: child) == "merged")
    }

    @Test("A merged child whose agent files belong to a base it does not merge into stays")
    func elsewhereKeepsChild() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        try disk.write(Self.skill, Self.agreed + "from the child\n", in: child.path)
        // Another folder that is there, so the record is not taken over by the new target.
        let other = disk.base.appending(path: "other-parent", directoryHint: .isDirectory)
        try disk.write(Self.skill, Self.agreed, in: other)
        try await pointRecord(of: child, at: other, in: disk)
        try await mergeAndStop(fixture)
        await settle(project)
        #expect(child.mergedTip != nil)
        #expect(child.agentFilesElsewhere)
        #expect(isListed(child, in: project), "\(String(describing: project.notice))")
        #expect(read(Self.skill, in: fixture.parent.path) == Self.agreed)
    }

    // MARK: - A child without a record

    @Test("A merged child without a synced-files record whose skill differs from the parent's stays, its edit kept")
    func unrecordedEditKeepsChild() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        try await dropRecord(of: child, in: disk)
        try disk.write(Self.skill, Self.agreed + "from the child\n", in: child.path)
        try await mergeAndStop(fixture)
        await settle(project)
        #expect(child.mergedTip != nil)
        #expect(isListed(child, in: project), "\(String(describing: project.notice))")
        #expect(read(Self.skill, in: child.path) == Self.agreed + "from the child\n")
        #expect(read(Self.skill, in: fixture.parent.path) == Self.agreed)
    }

    @Test("A merged child without a synced-files record whose files match the parent's is removed")
    func unrecordedSameGoes() async throws {
        let fixture = try await fixture()
        try await dropRecord(of: fixture.child, in: fixture.disk)
        try await mergeAndStop(fixture)
        #expect(await eventually { !isListed(fixture.child, in: fixture.project) })
    }

    // MARK: - A parent whose .claude is a link

    @Test("A merged child whose files, copied through the link of its parent's .claude, match the files there goes")
    func linkedParentSameGoes() async throws {
        let fixture = try await fixture(parentLink: true)
        try await mergeAndStop(fixture)
        #expect(await eventually { !isListed(fixture.child, in: fixture.project) })
    }

    @Test("A merged child whose skill differs from the one behind its parent's .claude link stays, its edit kept")
    func linkedParentEditKeepsChild() async throws {
        let fixture = try await fixture(parentLink: true)
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        try disk.write(Self.skill, Self.agreed + "from the child\n", in: child.path)
        try await mergeAndStop(fixture)
        await settle(project)
        #expect(child.mergedTip != nil)
        #expect(isListed(child, in: project), "\(String(describing: project.notice))")
        #expect(read(Self.skill, in: child.path) == Self.agreed + "from the child\n")
        #expect(read(Self.skill, in: fixture.parent.path) == Self.agreed)
    }

    // MARK: - A child whose parent is gone

    @Test("A child whose parent was deleted merges into main with its skill edit, which reaches main")
    func parentGoneMergesIntoMain() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        let repo = disk.repo()
        // Main's own edit of another line after the child was made stays.
        try disk.write(Self.skill, "one\ntwo\nthree\nfour from main\n", in: repo)
        try disk.write(Self.skill, "one\nchild's\nthree\nfour\n", in: child.path)
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(fixture.parent)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(fixture.parent.path))
        #expect(project.mergeParent(of: child) == nil)
        // Gone for good only once its Undo is over.
        await disk.app.workspaceTrash.trash.purgeWaiting()

        await review.finish.beginMerge(child)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(read("form.txt", in: repo) == "form\n", "\(String(describing: review.dialog))")
        #expect(child.isMerged)
        #expect(read(Self.skill, in: repo) == "one\nchild's\nthree\nfour from main\n")
        #expect(!child.agentFilesElsewhere)
        #expect(await project.agentCopies.uncarriedAgentFiles(of: child) == .none)
    }

    @Test("A child kept for a conflict with its parent merges into main once the parent is gone")
    func conflictWithGoneParentMergesIntoMain() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        let repo = disk.repo()
        try disk.write(Self.skill, "one\nparent's\nthree\nfour\n", in: fixture.parent.path)
        try disk.write(Self.skill, "one\nchild's\nthree\nfour\n", in: child.path)
        try await mergeAndStop(fixture)
        #expect(child.agentFileConflicts.map(\.path) == [Self.skill])
        try disk.write(Self.skill, "one\ntwo\nthree\nfour from main\n", in: repo)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(fixture.parent)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        await disk.app.workspaceTrash.trash.purgeWaiting()

        await review.finish.beginMerge(child)
        await review.finish.runMerge(.mergeCommit, deleteAfter: false)
        #expect(child.isMerged, "\(String(describing: review.dialog))")
        #expect(read(Self.skill, in: repo) == "one\nchild's\nthree\nfour from main\n")
        #expect(child.agentFileConflicts.isEmpty)
    }

    @Test("A parent deleted and brought back by Undo keeps its child's agent files its own")
    func parentUndoneKeepsRecord() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        try disk.write(Self.skill, Self.agreed + "from the child\n", in: child.path)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(fixture.parent)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(fixture.parent.path))
        await settle(project)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }

        await review.finish.undoDelete(undo)
        #expect(disk.exists(fixture.parent.path))
        await settle(project)
        #expect(project.mergeParent(of: child) != nil)
        #expect(!child.agentFilesElsewhere)
        await review.finish.beginDelete(child)
        #expect(try review.deleteDialog().lostAgentFiles.map(\.paths) == [[Self.skill]])
    }

    @Test("A parent Undo is bringing back is not gone: a check meanwhile leaves its child's agent files its own")
    func parentBeingRestored() async throws {
        let fixture = try await fixture()
        let (disk, project, child) = (fixture.disk, fixture.project, fixture.child)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(fixture.parent)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        await settle(project)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(disk.app.workspaceTrash.trash.takeForUndo(undo.batch) != nil)
        // The folder is on its way back: the child's files do not move to the parent's target.
        #expect(project.agentCopies.agentFilesBase(of: child)?.replacing == nil)
        disk.app.workspaceTrash.trash.finishUndo(undo.batch)
    }

    /// Removes the record and snapshot of the child's agent files, as a copy that failed or a parent without a record
    /// leaves it.
    private func dropRecord(of child: WorkspaceModel, in disk: DiskWorkspaces) async throws {
        let gitdir = try await disk.git("rev-parse", "--absolute-git-dir", in: child.path)
        let store = URL(filePath: gitdir.trimmingCharacters(in: .whitespacesAndNewlines))
            .appending(path: AgentFilesRecord.folderName)
        try FileManager.default.removeItem(at: store)
        #expect(await AgentFilesSync(git: disk.client).record(of: child.path) == nil)
    }

    /// Points the record of the child's agent files at `folder`.
    private func pointRecord(of child: WorkspaceModel, at folder: URL, in disk: DiskWorkspaces) async throws {
        let gitdir = try await disk.git("rev-parse", "--absolute-git-dir", in: child.path)
        let file = URL(filePath: gitdir.trimmingCharacters(in: .whitespacesAndNewlines))
            .appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        var record = try JSONDecoder().decode(AgentFilesRecord.self, from: Data(contentsOf: file))
        record.base = folder.path(percentEncoded: false)
        try JSONEncoder().encode(record).write(to: file)
    }
}
