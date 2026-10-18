import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

/// The main checkout's ignored `CLAUDE.md` and the contents of its ignored `.claude/` reach a new
/// workspace as links, and every removal takes only the links.
@Suite("Claude file links", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct ClaudeFileLinksTests {
    let manager = GitWorktreeManager(git: TempRepository.client, runner: TempRepository.runner, shell: "/bin/sh")

    private static let instructions = "Project rules\n"
    private static let skill = "---\nname: build\n---\n"

    /// A repository that keeps `CLAUDE.md` and `.claude/` out of git, as Drakkar's own does, with both on disk.
    private func ignoringProject() async throws -> (TempRepository, WorktreeLayout) {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("CLAUDE.md", Self.instructions)
        try repo.write(".claude/skills/build/SKILL.md", Self.skill)
        try repo.write(".claude/settings.local.json", "{}\n")
        try repo.write(".claude/worktrees/agent-old/file.txt", "old copy\n")
        return (repo, try await layout(of: repo))
    }

    private func layout(of repo: TempRepository) async throws -> WorktreeLayout {
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
        return try await manager.layout(for: repo.url, settings: settings)
    }

    private func create(
        _ options: WorkspaceOptions = WorkspaceOptions(),
        in repo: TempRepository,
        layout: WorktreeLayout
    ) async throws -> CreatedWorkspace {
        try await manager.create(
            options,
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            progress: nil
        )
    }

    private static func linkTarget(_ name: String, in folder: URL) -> String? {
        let link = folder.appending(path: name).path(percentEncoded: false)
        return try? FileManager.default.destinationOfSymbolicLink(atPath: link)
    }

    private static func isFolder(_ name: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
            && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private static func realPath(_ url: URL) -> String {
        realpath(url.path(percentEncoded: false), nil).map { path in
            defer { free(path) }
            return String(cString: path)
        } ?? url.path(percentEncoded: false)
    }

    private static func excludeLines(of repo: TempRepository) async throws -> [Substring] {
        let exclude = try await repo.git("rev-parse", "--path-format=absolute", "--git-path", "info/exclude")
        return ((try? String(contentsOfFile: exclude, encoding: .utf8)) ?? "").split(separator: "\n")
    }

    /// The main checkout's files are all still there, with their contents.
    private static func expectMainIntact(_ repo: TempRepository) {
        #expect(repo.read("CLAUDE.md") == instructions)
        #expect(repo.read(".claude/skills/build/SKILL.md") == skill)
        #expect(repo.read(".claude/settings.local.json") == "{}\n")
        #expect(repo.read(".claude/worktrees/agent-old/file.txt") == "old copy\n")
    }

    @Test("A new workspace links CLAUDE.md and each entry of .claude into a real .claude, and stays clean")
    func linksIgnored() async throws {
        let (repo, layout) = try await ignoringProject()
        let created = try await create(in: repo, layout: layout)
        let path = created.workspace.path
        let main = Self.realPath(repo.url)
        #expect(Self.linkTarget("CLAUDE.md", in: path) == main + "/CLAUDE.md")
        #expect(Self.isFolder(".claude", in: path))
        #expect(Self.linkTarget(".claude/skills", in: path) == main + "/.claude/skills")
        #expect(repo.read(".claude/skills/build/SKILL.md", in: path) == Self.skill)
        // Claude Code's own copies stay the main checkout's.
        #expect(!repo.exists(".claude/worktrees", in: path))
        #expect(created.failedCopies.isEmpty)
        #expect(try await repo.git("status", "--porcelain", in: path).isEmpty)
        #expect(try await repo.git("status", "--porcelain").isEmpty)
        let exclude = try await Self.excludeLines(of: repo)
        #expect(!exclude.contains("/.claude") && !exclude.contains("/CLAUDE.md"))
    }

    @Test("settings.local.json is the workspace's own copy: writing it leaves the main checkout's")
    func settingsStayPerWorkspace() async throws {
        let (repo, layout) = try await ignoringProject()
        let created = try await create(in: repo, layout: layout)
        let path = created.workspace.path
        #expect(Self.linkTarget(".claude/settings.local.json", in: path) == nil)
        #expect(created.copied.files == 1)
        try repo.write(".claude/settings.local.json", #"{"env": {"PORT": "41000"}}"#, in: path)
        #expect(repo.read(".claude/settings.local.json") == "{}\n")
    }

    @Test("A branch that tracks part of .claude gets no links there, and new files in it show in status")
    func trackedClaudeFolder() async throws {
        let (repo, layout) = try await ignoringProject()
        try await repo.git("switch", "--quiet", "-c", "keeps")
        try repo.write(".gitignore", "CLAUDE.md\n")
        try repo.write(".claude/agents/reviewer.md", "tracked\n")
        try await repo.git("add", ".gitignore", ".claude/agents/reviewer.md")
        try await repo.git("commit", "--quiet", "-m", "track an agent")
        try await repo.git("switch", "--quiet", "main")

        let path = try await create(WorkspaceOptions(base: "keeps"), in: repo, layout: layout).workspace.path
        #expect(repo.read(".claude/agents/reviewer.md", in: path) == "tracked\n")
        #expect(Self.linkTarget(".claude/skills", in: path) == nil)
        #expect(!repo.exists(".claude/skills", in: path))
        try repo.write(".claude/agents/new.md", "agent's\n", in: path)
        let changes = try await TempRepository.client.status(in: path).changes.map(\.path)
        #expect(changes.contains(".claude/agents/new.md"))
    }

    @Test("A tracked CLAUDE.md is left as checked out; what the main checkout lacks or git sees is not linked")
    func leavesTrackedAndUnignored() async throws {
        let repo = try await TempRepository()
        try repo.write("CLAUDE.md", "committed\n")
        try await repo.commitAll("init")
        try repo.write("CLAUDE.md", "edited in main\n")
        // Untracked but not ignored: Drakkar must not guess it belongs out of git.
        try repo.write(".claude/skills/build/SKILL.md", Self.skill)
        let path = try await create(in: repo, layout: try await layout(of: repo)).workspace.path
        #expect(Self.linkTarget("CLAUDE.md", in: path) == nil)
        #expect(repo.read("CLAUDE.md", in: path) == "committed\n")
        #expect(!repo.exists(".claude", in: path))

        let bare = try await TempRepository()
        try bare.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try await bare.commitAll("init")
        let empty = try await create(in: bare, layout: try await layout(of: bare)).workspace.path
        #expect(!bare.exists("CLAUDE.md", in: empty))
        #expect(!bare.exists(".claude", in: empty))
    }

    @Test("What the copy already has is kept; the links fill in the rest")
    func keepsExisting() async throws {
        let (repo, _) = try await ignoringProject()
        let workspace = repo.sibling("by hand")
        try await repo.git("worktree", "add", "--quiet", "-b", "by-hand", workspace.path(percentEncoded: false))
        try repo.write(".claude/skills/own.md", "mine\n", in: workspace)
        await ClaudeFileLinks.link(from: repo.url, into: workspace, runner: TempRepository.runner)
        #expect(Self.linkTarget(".claude/skills", in: workspace) == nil)
        #expect(repo.read(".claude/skills/own.md", in: workspace) == "mine\n")
        #expect(Self.linkTarget("CLAUDE.md", in: workspace) != nil)
    }

    @Test("Files the project copies stay copies; nothing is copied through a link")
    func copiesWinOverLinks() async throws {
        let (repo, layout) = try await ignoringProject()
        try repo.write(".worktreeinclude", ".claude/agents/\nCLAUDE.md\n")
        try await repo.commitAll("include")
        try repo.write(".claude/agents/reviewer.md", "agent\n")
        let created = try await create(in: repo, layout: layout)
        let path = created.workspace.path
        #expect(created.failedCopies.isEmpty)
        #expect(Self.isFolder(".claude/agents", in: path))
        #expect(Self.linkTarget("CLAUDE.md", in: path) == nil)
        #expect(repo.read("CLAUDE.md", in: path) == Self.instructions)
        #expect(Self.linkTarget(".claude/skills", in: path) != nil)
        #expect(WorkspaceCopier.passesThroughLink(".claude/skills/build/SKILL.md", in: path))
        #expect(!WorkspaceCopier.passesThroughLink(".claude/agents/reviewer.md", in: path))
        Self.expectMainIntact(repo)
    }

    @Test("Uncommitted work in a linked workspace shows as before, and only it")
    func dirtyStillSeen() async throws {
        let (repo, layout) = try await ignoringProject()
        let path = try await create(in: repo, layout: layout).workspace.path
        try repo.write("new.txt", "work\n", in: path)
        let changes = try await TempRepository.client.status(in: path).changes.map(\.path)
        #expect(changes == ["new.txt"])
    }

    @Test("Delete to the trash and the purge take only the links; the main checkout's files stay")
    func trashAndPurgeKeepMain() async throws {
        let (repo, layout) = try await ignoringProject()
        let path = try await create(in: repo, layout: layout).workspace.path
        let result = await manager.remove(
            plan: [.remove(path, force: .none)],
            in: repo.url,
            preferences: ProjectPreferences(root: repo.url),
            trash: TrashRequest(root: repo.sibling("root"), batch: UUID())
        )
        #expect(result.completed)
        let record = try #require(result.trashed.first)
        #expect(Self.linkTarget(".claude/skills", in: record.trashedFolder) != nil)
        try await WorktreeTrash.erase(record)
        #expect(!FileManager.default.fileExists(atPath: record.trashedFolder.path(percentEncoded: false)))
        Self.expectMainIntact(repo)
    }

    @Test("Delete without the trash and a forced git removal take only the links")
    func gitRemoveKeepsMain() async throws {
        let (repo, layout) = try await ignoringProject()
        let first = try await create(in: repo, layout: layout).workspace.path
        let plain = await manager.remove(
            plan: [.remove(first, force: .none)],
            in: repo.url,
            preferences: ProjectPreferences(root: repo.url),
            trash: nil
        )
        #expect(plain.completed)
        #expect(!FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
        Self.expectMainIntact(repo)

        let second = try await create(in: repo, layout: layout).workspace.path
        try repo.write("new.txt", "work\n", in: second)
        try await TempRepository.client.removeWorktree(at: second, force: .dirty, in: repo.url)
        #expect(!FileManager.default.fileExists(atPath: second.path(percentEncoded: false)))
        Self.expectMainIntact(repo)
    }
}
