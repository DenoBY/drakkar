import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Linked worktrees", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct LinkedWorktreesTests {
    let manager = GitWorktreeManager(git: TempRepository.client, runner: TempRepository.runner, shell: "/bin/sh")

    /// Two repositories with one commit each, both named `repo`, sharing a workspace root next to the first.
    private struct Pair {
        let first: TempRepository
        let second: TempRepository
        let root: URL
        let options: LinkedWorkspaceOptions
    }

    private func pair(branch: String? = "feature/login", secondBase: String = "main") async throws -> Pair {
        let first = try await TempRepository()
        let second = try await TempRepository()
        for repo in [first, second] {
            try repo.write("README.md", "readme\n")
            try await repo.commitAll("init")
        }
        let root = first.sibling("root")
        var settings = Settings()
        settings.worktreesFolder = root.path(percentEncoded: false)
        let options = LinkedWorkspaceOptions(
            id: UUID(),
            branch: branch,
            primary: LinkedMemberOptions(
                project: first.url,
                layout: try await manager.layout(for: first.url, settings: settings),
                base: "main",
                preferences: ProjectPreferences(root: first.url)
            ),
            others: [
                LinkedMemberOptions(
                    project: second.url,
                    layout: try await manager.layout(for: second.url, settings: settings),
                    base: secondBase,
                    preferences: ProjectPreferences(root: second.url)
                )
            ]
        )
        return Pair(first: first, second: second, root: root, options: options)
    }

    private func worktreeCount(_ repo: TempRepository) async throws -> Int {
        try await TempRepository.client.worktrees(in: repo.url).count
    }

    @Test("Both worktrees go side by side under links/ws-N on one branch, their markers carrying the link id")
    func createsPair() async throws {
        let pair = try await pair()
        let created = try await manager.createLinked(pair.options, progress: nil)
        #expect(created.name == "ws-1")
        #expect(created.branch == "feature/login")
        let folders = created.members.map(\.workspace.path)
        // Both repositories are named `repo`: the second folder gets a suffix.
        #expect(folders.map(\.lastPathComponent) == ["repo", "repo-2"])
        #expect(folders.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "ws-1" })
        #expect(folders[0].deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "links")
        for (repo, folder) in zip([pair.first, pair.second], folders) {
            #expect(try await repo.git("rev-parse", "--abbrev-ref", "HEAD", in: folder) == "feature/login")
            let marker = try await manager.markers.read(in: folder)
            #expect(marker?.linkID == pair.options.id)
            #expect(marker?.name == "ws-1")
        }
        // Each half runs its own servers, so each gets its own block of ports.
        let blocks = created.members.compactMap(\.ports)
        #expect(blocks.count == 2 && blocks[0] != blocks[1])
        #expect(try await manager.markers.read(in: folders[1])?.ports == blocks[1])
    }

    @Test("When the second repository refuses, the first one's worktree and branch are removed again")
    func rollsBack() async throws {
        let pair = try await pair(secondBase: "no-such-branch")
        do {
            _ = try await manager.createLinked(pair.options, progress: nil)
            Issue.record("expected the creation to fail")
        } catch {
            #expect(error.project == pair.second.url)
            #expect(error.leftBehind.isEmpty)
            guard case .git = error.error else {
                Issue.record("expected git's refusal, got \(error.error)")
                return
            }
        }
        #expect(try await worktreeCount(pair.first) == 1)
        #expect(try await pair.first.git("branch", "--list", "feature/login").isEmpty)
        let links = pair.root.appending(path: "links", directoryHint: .isDirectory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: links.path(percentEncoded: false)).isEmpty)
    }

    @Test("A branch taken in the second repository stops the creation before anything is made")
    func branchTaken() async throws {
        let pair = try await pair()
        try await pair.second.git("branch", "feature/login")
        do {
            _ = try await manager.createLinked(pair.options, progress: nil)
            Issue.record("expected the creation to fail")
        } catch {
            #expect(error.project == pair.second.url)
            #expect(error.error == .branchTaken("feature/login"))
        }
        #expect(try await worktreeCount(pair.first) == 1)
        #expect(try await pair.first.git("branch", "--list", "feature/login").isEmpty)
    }

    @Test("The name is the next ws-N free in every repository and among the link folders")
    func nextFreeName() async throws {
        let pair = try await pair(branch: nil)
        try await pair.first.git("branch", "ws-1")
        try await pair.second.git("branch", "ws-2")
        try FileManager.default.createDirectory(
            at: pair.root.appending(path: "links/ws-3"),
            withIntermediateDirectories: true
        )
        #expect(try await manager.nextFreeLinkName(in: pair.options.members) == "ws-4")
        let created = try await manager.createLinked(pair.options, progress: nil)
        #expect(created.name == "ws-4")
        #expect(created.branch == "ws-4")
    }

    @Test("Clearing the link id leaves the rest of the marker")
    func clearsLinkID() async throws {
        let pair = try await pair()
        let created = try await manager.createLinked(pair.options, progress: nil)
        let folder = created.members[1].workspace.path
        try await manager.setLinkID(nil, of: folder)
        let marker = try await manager.markers.read(in: folder)
        #expect(marker?.linkID == nil)
        #expect(marker?.branch == "feature/login")
    }

    @Test("Link folders are named after the repositories; a repeated name, in any case, gets a number")
    func linkFolders() {
        let root = URL(filePath: "/w/", directoryHint: .isDirectory)
        let folders = WorktreeLayout.linkFolders(
            root: root,
            name: "ws-2",
            projects: [URL(filePath: "/a/app/"), URL(filePath: "/b/App/"), URL(filePath: "/c/web")]
        )
        #expect(
            folders.map { $0.path(percentEncoded: false) } == [
                "/w/links/ws-2/app/", "/w/links/ws-2/App-2/", "/w/links/ws-2/web/",
            ]
        )
    }
}
