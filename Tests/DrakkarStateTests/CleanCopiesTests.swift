import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Clean up of `⑂ N agent worktrees` on a repository on disk: the count, which copies go and which
/// stay, the re-check before each goes, one Undo for all, and copies with and without Drakkar's marker.
@Suite("Clean up agents' copies", .serialized)
@MainActor
struct CleanCopiesTests {
    private static let session = "3a651bcb-7015-4a40-884c-756d61ef59d2"

    private func head(of repo: URL, disk: DiskWorkspaces) async throws -> String {
        try await disk.git("rev-parse", "HEAD", in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func names(_ going: [CopyCleanupPlan.Going]) -> Set<String> {
        Set(going.map(\.copy.folderName))
    }

    private func undo(of project: ProjectStore) -> DeleteUndo? {
        guard case .removedCopies(_, _, let undo) = project.notice else {
            Issue.record("expected a removed-copies notice, got \(String(describing: project.notice))")
            return nil
        }
        return undo
    }

    @Test("The count waits for a check; clean copies go, ones with work or in use stay, wf_ ones included")
    func plan() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let workflow = try await disk.addClaudeCopy("wf_01b6360f-ad1-1", base: base, in: repo)
        try await disk.addClaudeCopy("agent-a1", base: base, in: repo)
        let committed = try await disk.addClaudeCopy("wf_317033e8-b56-3", base: base, in: repo)
        try disk.write("new.txt", "one\ntwo\n", in: committed)
        try await disk.commitAll("copy work", in: committed)
        let dirty = try await disk.addClaudeCopy("editor-fixes-test", base: base, in: repo)
        try disk.write("README.md", "changed\n", in: dirty)
        let busy = try await disk.addClaudeCopy("agent-busy", base: base, in: repo)
        let pid = try disk.startProcess(in: busy)
        defer { disk.stopProcess(pid) }
        // A copy merged into main loses nothing either.
        let merged = try await disk.addClaudeCopy("wf_merged-2", base: base, in: repo)
        try disk.write("merged.txt", "m\n", in: merged)
        try await disk.commitAll("merged work", in: merged)
        try await disk.git("merge", "--ff-only", "--quiet", "worktree-wf_merged-2", in: repo)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: project.main).count == 6)
        #expect(project.cleanCopyCount(under: project.main.path) == nil)

        await project.refreshBusy()
        #expect(project.cleanCopyCount(under: project.main.path) == 3)

        let plan = try #require(await project.planCleanup(under: project.main.path))
        #expect(names(plan.going) == ["wf_01b6360f-ad1-1", "agent-a1", "wf_merged-2"])
        let staying = Dictionary(plan.staying.map { ($0.name, $0.reason) }, uniquingKeysWith: { first, _ in first })
        #expect(staying.count == 3)
        #expect(staying["agent-busy"] == .inUse)
        #expect(staying["wf_317033e8-b56-3"] == .work(additions: 2, deletions: 0, uncommitted: 0, commits: 1))
        guard case .work(_, _, let uncommitted, _) = staying["editor-fixes-test"] else {
            Issue.record("expected editor-fixes-test to stay with work")
            return
        }
        #expect(uncommitted == 1)
        #expect(plan.parentBranch == project.main.branch)
        #expect(disk.exists(workflow))
    }

    @Test("A copy that got a commit after the confirmation stays; Undo brings the rest back at once")
    func recheckAndUndo() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let base = try await head(of: repo, disk: disk)
        let first = try await disk.addClaudeCopy("wf_aaa-1", base: base, in: repo)
        let second = try await disk.addClaudeCopy("agent-b2", base: base, in: repo)
        let late = try await disk.addClaudeCopy("wf_aaa-3", base: base, in: repo)
        await project.refreshGit()
        let plan = try #require(await project.planCleanup(under: project.main.path))
        #expect(plan.going.count == 3)

        try disk.write("late.txt", "late\n", in: late)
        try await disk.commitAll("late work", in: late)
        await project.runCleanup(plan)

        #expect(!disk.exists(first) && !disk.exists(second))
        #expect(disk.exists(late))
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["wf_aaa-3"])
        guard case .removedCopies(let title, let detail, _) = project.notice else {
            Issue.record("expected a removed-copies notice, got \(String(describing: project.notice))")
            return
        }
        #expect(title == "Deleted 2 clean agent worktrees")
        #expect(detail?.contains("wf_aaa-3") == true)
        // The branches wait for the purge.
        #expect(!(try await disk.git("branch", "--list", "worktree-wf_aaa-1", in: repo)).isEmpty)

        await project.undoMergedRemoval(try #require(undo(of: project)))
        #expect(disk.exists(first) && disk.exists(second))
        await project.refreshGit()
        let back = Set(project.agentWorktrees(of: project.main).map(\.folderName))
        #expect(back == ["wf_aaa-1", "agent-b2", "wf_aaa-3"])
    }

    @Test("A subagent's copy with Drakkar's marker stays while its subagent runs and goes once it stopped")
    func markedCopy() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        let project = await disk.open(repo)
        let tab = project.addTab(in: project.main.path, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first).agentID
        func send(_ name: HookEvent.Name, subagent: String? = nil) {
            disk.app.handle(HookEvent(name: name, sessionID: Self.session, agentID: agent, subagentID: subagent))
        }
        send(.sessionStart)
        send(.subagentStart, subagent: "a7")
        let scripts = try WorktreeHooks.write(
            in: AppSupportFolder(url: disk.base.appending(path: "support", directoryHint: .isDirectory))
        )
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": Self.session, "cwd": repo.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": "agent-a7",
        ])
        let result = try await disk.runner.run(
            ProcessRequest(
                executable: scripts.create.path(percentEncoded: false),
                environment: project.workspaceEnvironment(of: tab),
                input: input,
                timeout: .seconds(30)
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let copy = URL(
            filePath: result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
        await project.refreshGit()
        #expect(project.subagentCopies().count == 1)

        let busy = try #require(await project.planCleanup(under: project.main.path))
        #expect(busy.going.isEmpty)
        #expect(busy.staying.map(\.reason) == [.inUse])

        // On a branch of its own Drakkar's automatic removal leaves it to the user.
        try await disk.git("checkout", "--quiet", "-b", "mine", in: copy)
        send(.subagentStop, subagent: "a7")
        await project.refreshGit()
        #expect(await eventuallyOnDisk { project.subagentCheckTask == nil && project.refreshTask == nil })
        #expect(disk.exists(copy))

        let free = try #require(await project.planCleanup(under: project.main.path))
        #expect(free.going.count == 1)
        await project.runCleanup(free)
        #expect(!disk.exists(copy))
        #expect(project.subagentCopies().isEmpty)
    }
}
