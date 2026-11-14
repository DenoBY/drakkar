import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Review's Merge on real repositories where someone else's work could be lost: a rebase under a working
/// agent or over uncommitted files, and main's changes a merge left in the stash.
@Suite("Merge keeps others' work", .serialized, .hangGuard)
@MainActor
struct MergeSafetyTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
        /// The pane of the workspace's agent.
        let agent: String

        var repo: URL { disk.repo() }
        var review: ReviewStore { disk.center.store(for: project) }
    }

    /// A repository opened with one workspace that has a commit of its own, main moved on meanwhile.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        try disk.write("work.txt", "work\n", in: workspace.path)
        try await disk.commitAll("work", in: workspace.path)
        try disk.write("main.txt", "main\n", in: disk.repo())
        try await disk.commitAll("main moved", in: disk.repo())
        await project.refreshGit()
        let agent = try #require(project.tabs(for: workspace).first?.orderedPanes.first)
        return Fixture(disk: disk, project: project, workspace: workspace, agent: agent.agentID)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// Returns true when the Merge dialog is still open and offers every way: a refused rebase leaves it so.
    private func dialogStaysOpen(_ review: ReviewStore) -> Bool {
        guard case .merge(let facts) = review.dialog else { return false }
        return facts.refusal == nil
    }

    // MARK: - Rebase

    @Test("Rebase is refused while the workspace's agent works: its branch stays as it was")
    func rebaseRefusedWhileAgentWorks() async throws {
        let fixture = try await fixture()
        let head = try await fixture.disk.git("rev-parse", "HEAD", in: fixture.workspace.path)
        await fixture.review.beginMerge(fixture.workspace)
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.agent))
        await fixture.review.runMerge(.rebase, deleteAfter: false)
        #expect(
            fixture.review.notice
                == .failure(
                    title: "Nothing merged",
                    detail: "Its agent is working — a rebase rewrites the branch under it. Try again when it stops."
                )
        )
        #expect(dialogStaysOpen(fixture.review))
        #expect(read("work.txt", in: fixture.repo) == nil)
        #expect(try await fixture.disk.git("rev-parse", "HEAD", in: fixture.workspace.path) == head)
    }

    @Test("Rebase is refused while the workspace has uncommitted changes: nothing goes to the stash")
    func rebaseRefusedWithUncommitted() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("work.txt", "agent's draft\n", in: fixture.workspace.path)
        await fixture.review.beginMerge(fixture.workspace)
        await fixture.review.runMerge(.rebase, deleteAfter: false)
        #expect(
            fixture.review.notice
                == .failure(
                    title: "Nothing merged",
                    detail: "Workspace has uncommitted changes — commit them first to rebase."
                )
        )
        #expect(dialogStaysOpen(fixture.review))
        #expect(read("work.txt", in: fixture.repo) == nil)
        #expect(read("work.txt", in: fixture.workspace.path) == "agent's draft\n")
        #expect(try await fixture.disk.git("stash", "list", in: fixture.repo).isEmpty)
    }

    @Test("Rebase of a clean workspace whose agent is idle still merges")
    func rebaseOfIdleWorkspace() async throws {
        let fixture = try await fixture()
        await fixture.review.beginMerge(fixture.workspace)
        await fixture.review.runMerge(.rebase, deleteAfter: false)
        #expect(read("work.txt", in: fixture.repo) == "work\n", "\(String(describing: fixture.review.dialog))")
    }

    // MARK: - Main's agent

    /// A repository opened with `shared.txt` and one workspace whose commit adds a line to it, and a claude in
    /// main's tabs that works.
    private func mainAgentWorking() async throws -> (Fixture, main: PaneModel) {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        try disk.write("shared.txt", "line\n", in: disk.repo())
        try await disk.commitAll("shared", in: disk.repo())
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project)
        try disk.write("shared.txt", "line\nfeature\n", in: workspace.path)
        try await disk.commitAll("feature", in: workspace.path)
        await project.refreshGit()
        let agent = try #require(project.tabs(for: workspace).first?.orderedPanes.first)
        let main = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { main.command != nil })
        disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: main.hookSession, agentID: main.agentID))
        #expect(main.displayStatus.isBusy)
        return (Fixture(disk: disk, project: project, workspace: workspace, agent: agent.agentID), main)
    }

    private func head(of fixture: Fixture) async throws -> String {
        try await fixture.disk.git("rev-parse", "HEAD", in: fixture.repo)
    }

    @Test("Merge is refused while main's agent works on a file the merge changes: main's files stay on disk")
    func refusedWhileMainAgentWorksOnMergedFile() async throws {
        let (fixture, _) = try await mainAgentWorking()
        try fixture.disk.write("shared.txt", "top\nline\n", in: fixture.repo)
        let before = try await head(of: fixture)
        await fixture.review.beginMerge(fixture.workspace)
        await fixture.review.runMerge(.mergeCommit, deleteAfter: false)
        let refusal = MergeRefusal.targetAgentWorking(name: "main", stash: .changes(paths: ["shared.txt"]))
        #expect(refusal.reason.hasPrefix("main's agent is working on shared.txt, which this merge changes"))
        #expect(fixture.review.notice == .failure(title: "Nothing merged", detail: refusal.reason))
        guard case .merge(let facts) = fixture.review.dialog else {
            Issue.record("The Merge dialog closed: \(String(describing: fixture.review.dialog))")
            return
        }
        #expect(facts.refusal == refusal)
        #expect(try await head(of: fixture) == before)
        #expect(read("shared.txt", in: fixture.repo) == "top\nline\n")
        #expect(try await fixture.disk.git("stash", "list", in: fixture.repo).isEmpty)
    }

    @Test("An agent's merge is refused while main's agent works on a file the merge changes")
    func agentMergeRefusedWhileMainAgentWorks() async throws {
        let (fixture, _) = try await mainAgentWorking()
        try fixture.disk.write("shared.txt", "top\nline\n", in: fixture.repo)
        let before = try await head(of: fixture)
        let merge = await fixture.review.mergeForAgent(
            fixture.workspace,
            deleteAfter: false,
            title: nil,
            caller: fixture.agent
        )
        let reason = MergeRefusal.targetAgentWorking(name: "main", stash: .changes(paths: ["shared.txt"])).reason
        #expect(merge.outcome == .refused(reason))
        #expect(try await head(of: fixture) == before)
        #expect(read("shared.txt", in: fixture.repo) == "top\nline\n")
    }

    @Test("A merge that meets none of main's changes goes in under main's working agent and leaves them in place")
    func mergesBesideMainAgentsFiles() async throws {
        let (fixture, _) = try await mainAgentWorking()
        try fixture.disk.write("notes.txt", "agent's draft\n", in: fixture.repo)
        await fixture.review.beginMerge(fixture.workspace)
        await fixture.review.runMerge(.mergeCommit, deleteAfter: false)
        let notice = String(describing: fixture.review.notice)
        #expect(read("shared.txt", in: fixture.repo) == "line\nfeature\n", "\(notice)")
        #expect(read("notes.txt", in: fixture.repo) == "agent's draft\n")
        #expect(try await fixture.disk.git("stash", "list", in: fixture.repo).isEmpty)
        #expect(try await fixture.disk.git("diff", "--name-only", "HEAD^1", "HEAD", in: fixture.repo) == "shared.txt")
    }

    @Test("Main's own agent merging puts main's changes aside and back: the call itself is its work")
    func mainAgentMergesItself() async throws {
        let (fixture, main) = try await mainAgentWorking()
        try fixture.disk.write("shared.txt", "top\nline\n", in: fixture.repo)
        let merge = await fixture.review.mergeForAgent(
            fixture.workspace,
            deleteAfter: false,
            title: nil,
            caller: main.agentID
        )
        #expect(merge.outcome.isMerged, "\(merge.outcome)")
        #expect(read("shared.txt", in: fixture.repo) == "top\nline\nfeature\n")
        #expect(try await fixture.disk.git("stash", "list", in: fixture.repo).isEmpty)
    }

    // MARK: - Stash left by a merge

    @Test("Main's changes a merge left in the stash are told when the project opens")
    func leftoverMergeStashTold() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write("notes.txt", "main's draft\n", in: repo)
        try await disk.git("add", "notes.txt", in: repo)
        try await disk.git("stash", "push", "--quiet", "--message", "Drakkar: before merging feature/form", in: repo)
        let stash = try await disk.git("rev-parse", "--short=7", "refs/stash", in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        #expect(await eventually { project.notice != nil })
        #expect(
            project.notice
                == .failure(
                    title: "Uncommitted changes kept in stash \(stash)",
                    detail: "A merge of feature/form set them aside and did not put them back. "
                        + "Bring them back with git stash pop --index stash@{0}."
                )
        )
    }

    @Test("Someone's own stash is not told when the project opens")
    func ownStashNotTold() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write("notes.txt", "draft\n", in: repo)
        try await disk.git("add", "notes.txt", in: repo)
        try await disk.git("stash", "push", "--quiet", "--message", "my draft", in: repo)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        await project.refreshGit()
        #expect(project.notice == nil)
    }
}
