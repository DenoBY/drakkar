import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// Edge cases of the inventory, the removal and the layout on real repositories.
@Suite("Worktree services edge cases", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeEdgeServicesTests {
    @Test("A real path resolves through the nearest existing folder when the path itself is gone")
    func realPathOfMissingFolder() throws {
        let temporary = FileManager.default.temporaryDirectory
        let real = FilePaths.realPath(of: temporary)
        try #require(real.hasPrefix("/private/"))
        let missing = temporary.appending(path: "gone-\(UUID().uuidString)/sub", directoryHint: .isDirectory)
        let privateSpelling = URL(filePath: real, directoryHint: .isDirectory)
            .appending(path: missing.pathComponents.suffix(2).joined(separator: "/"), directoryHint: .isDirectory)
        #expect(FilePaths.realPath(of: missing) == FilePaths.realPath(of: privateSpelling))
        #expect(FilePaths.realPath(of: missing).hasPrefix("/private/"))
    }

    @Test("Two workspaces at the copy's base leave a Claude copy without a session under the main checkout")
    func ambiguousBetweenWorkspaces() async throws {
        let fixture = try await WorktreeFixture()
        let twin = fixture.root.appending(path: "repo-0000abcd/ws-2", directoryHint: .isDirectory)
        try await TempRepository.client.addWorktree(
            at: twin,
            newBranch: "ws-2",
            base: fixture.workspaceHead,
            in: fixture.repo.url
        )
        try Data(fixture.workspaceHead.utf8)
            .write(to: try await fixture.gitdir(of: fixture.copy).appending(path: "CLAUDE_BASE"))
        let inventory = try await fixture.inventory()
        #expect(samePath(inventory.entry(fixture.copy)?.parent, fixture.repo.url))

        // The live session decides between them and is remembered.
        try await fixture.lockCopy(pid: 4242)
        try fixture.writeSession(pid: 4242, cwd: twin.appending(path: "deleted/since"))
        let live = try await fixture.inventory { $0 == 4242 }
        #expect(samePath(live.entry(fixture.copy)?.parent, twin))
        let later = try await fixture.inventory()
        #expect(samePath(later.entry(fixture.copy)?.parent, twin))
    }

    @Test("A session directory spelled /var finds the workspace git spells /private/var")
    func sessionSpelledThroughSymlink() async throws {
        let fixture = try await WorktreeFixture()
        try await fixture.lockCopy(pid: 4242)
        let path = fixture.workspace.path(percentEncoded: false)
        try #require(path.hasPrefix("/private/"))
        let spelled = URL(filePath: String(path.dropFirst("/private".count)), directoryHint: .isDirectory)
        try fixture.writeSession(pid: 4242, cwd: spelled.appending(path: "not-made-yet"))
        let inventory = try await fixture.inventory { $0 == 4242 }
        #expect(samePath(inventory.entry(fixture.copy)?.parent, fixture.workspace))
    }

    @Test("A copy whose folder is gone is listed prunable and its entry goes with the workspace")
    func prunableCopyGoesWithWorkspace() async throws {
        let fixture = try await WorktreeFixture()
        let nested = fixture.workspace.appending(path: ".claude/worktrees/agent-gone", directoryHint: .isDirectory)
        try await TempRepository.client.addWorktree(
            at: nested,
            newBranch: "worktree-agent-gone",
            base: "HEAD",
            in: fixture.workspace
        )
        try FileManager.default.removeItem(at: nested)
        let inventory = try await fixture.inventory()
        let gone = try #require(inventory.entry(nested))
        #expect(gone.worktree.isPrunable)
        #expect(samePath(gone.parent, fixture.workspace))
        #expect(inventory.gitdirs[gone.worktree.path] != nil)

        let facts = Dictionary(uniqueKeysWithValues: inventory.entries.map { ($0.worktree.path, RemovalFacts()) })
        let plan = try WorktreeRemovalPlan.make(
            target: fixture.workspace,
            worktrees: inventory.entries,
            facts: facts,
            hasTeardown: false,
            choice: RemovalChoice(deleteBranch: .force)
        )
        guard case .steps(let steps) = plan else {
            Issue.record("expected steps")
            return
        }
        #expect(steps.first == .dropStaleEntry(gone.worktree.path))
        let manager = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: TempRepository.appRunner,
            shell: "/bin/sh"
        )
        let result = await manager.remove(
            plan: steps,
            in: fixture.repo.url,
            preferences: ProjectPreferences(root: fixture.repo.url),
            trash: nil,
            projects: nil
        )
        #expect(result.completed)
        let after = try await TempRepository.client.worktrees(in: fixture.repo.url)
        #expect(!after.contains { samePath($0.path, nested) || samePath($0.path, fixture.workspace) })
    }

    @Test("Repositories with one folder name in different places get different keys")
    func repoKeys() async throws {
        let first = try await TempRepository()
        let second = try await TempRepository()
        try first.write("a", "a")
        try await first.commitAll("a")
        try second.write("a", "a")
        try await second.commitAll("a")
        let manager = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: TempRepository.appRunner,
            shell: "/bin/sh"
        )
        let one = try await manager.layout(for: first.url, settings: Settings())
        let two = try await manager.layout(for: second.url, settings: Settings())
        #expect(one.repoKey.hasPrefix("repo-") && two.repoKey.hasPrefix("repo-"))
        #expect(one.repoKey != two.repoKey)
        // A linked worktree of the same repository shares the key: it is one common dir.
        let linked = first.sibling("linked")
        try await TempRepository.client.addWorktree(at: linked, newBranch: "l", base: "HEAD", in: first.url)
        let fromLinked = try await manager.layout(for: linked, settings: Settings())
        #expect(fromLinked.repoKey.hasSuffix(String(one.repoKey.suffix(8))))
    }
}
