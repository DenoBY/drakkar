import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite(
    "Synced roots git sees, and Ignore on this Mac",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct VisibleToGitTests {
    private let tools = LocalWorkspaceFileTools(
        git: TempRepository.client,
        settings: WorkspaceSettingsDisk(log: DrakkarLog.silent, git: TempRepository.client)
    )

    /// A repository that ignores `CLAUDE.md` and commits `AGENTS.md` and `.claude/settings.json`.
    private func project() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n")
        try repo.write("AGENTS.md", "agents\n")
        try repo.write(".claude/settings.json", "{}\n")
        try await repo.commitAll("init")
        return repo
    }

    @Test("Untracked and not ignored is visible; ignored, tracked, a folder with a tracked file or missing is not")
    func detects() async throws {
        let repo = try await project()
        try repo.write("CLAUDE.md", "ignored\n")
        try repo.write("CLAUDE.local.md", "mine\n")
        try repo.write("docs/private/notes.md", "notes\n")
        try repo.write(".claude/skills/build/SKILL.md", "skill\n")
        let asked = ["CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", ".claude", "docs/private", "GEMINI.md"]
        #expect(await tools.visibleToGit(asked, in: repo.url) == ["CLAUDE.local.md", "docs/private"])
        #expect(await tools.visibleToGit([], in: repo.url) == [])
    }

    @Test("Ignore on this Mac writes one anchored line, once, keeps the other lines and commits nothing")
    func ignores() async throws {
        let repo = try await project()
        try repo.write("CLAUDE.local.md", "mine\n")
        let exclude = repo.url.appending(path: ".git/info/exclude")
        try repo.write(".git/info/exclude", "# mine\n*.log\n")
        let head = try await repo.git("rev-parse", "HEAD")

        try await tools.ignoreOnThisMac("CLAUDE.local.md", in: repo.url)
        try await tools.ignoreOnThisMac("CLAUDE.local.md", in: repo.url)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "# mine\n*.log\n/CLAUDE.local.md\n")
        #expect(await tools.visibleToGit(["CLAUDE.local.md"], in: repo.url) == [])
        #expect(await tools.ignoredPaths(["CLAUDE.local.md"], in: repo.url) == ["CLAUDE.local.md"])
        #expect(try await repo.git("status", "--porcelain").isEmpty)
        #expect(try await repo.git("rev-parse", "HEAD") == head)
    }

    @Test("From a workspace the line goes to the info/exclude the main checkout shares")
    func sharedExclude() async throws {
        let repo = try await project()
        let workspace = repo.sibling("ws-1")
        try await repo.git("worktree", "add", "--quiet", "-b", "ws-1", workspace.path(percentEncoded: false), "HEAD")
        try repo.write("notes/a.md", "mine\n")

        // A folder, as git lists it, keeps its `/`: the line the Files tree writes for it.
        try await tools.ignoreOnThisMac("notes/", in: workspace)
        let exclude = repo.url.appending(path: ".git/info/exclude")
        #expect(try String(contentsOf: exclude, encoding: .utf8).split(separator: "\n").last == "/notes/")
        #expect(await tools.visibleToGit(["notes"], in: repo.url) == [])
    }
}
