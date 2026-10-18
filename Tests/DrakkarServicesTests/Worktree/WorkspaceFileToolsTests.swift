import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Workspace file tools", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorkspaceFileToolsTests {
    private let tools = LocalWorkspaceFileTools(runner: TempRepository.runner)

    /// A repository that ignores the usual heavy folders, with `Vendor/` (150 bytes and a link out),
    /// `node_modules/`, `.env` and an unignored `.venv/` on disk.
    private func project() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "vendor/\nnode_modules/\n.env\n")
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("Vendor/a.txt", String(repeating: "a", count: 100))
        try repo.write("Vendor/sub/b.txt", String(repeating: "b", count: 50))
        try repo.write("outside.txt", String(repeating: "o", count: 1000), in: repo.sibling("elsewhere"))
        try FileManager.default.createSymbolicLink(
            at: repo.url.appending(path: "Vendor/link"),
            withDestinationURL: repo.sibling("elsewhere").appending(path: "outside.txt")
        )
        try repo.write("node_modules/pkg/index.js", "x")
        try repo.write(".env", "KEY=1\n")
        try repo.write(".venv/bin/python", "py")
        return repo
    }

    /// Adds a linked worktree on a new branch next to the repository.
    private func worktree(_ name: String, of repo: TempRepository, from folder: URL? = nil) async throws -> URL {
        let path = repo.sibling(name)
        try await repo.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "drakkar/\(name)",
            path.path(percentEncoded: false),
            "HEAD",
            in: folder
        )
        return path
    }

    /// Writes the marker the `worktree-create` hook leaves in a copy made from `parent`.
    private func markCopy(
        _ copy: URL,
        parent: URL,
        of repo: TempRepository,
        createdBy: WorkspaceCreator = .subagent
    ) async throws {
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: repo.url.path(percentEncoded: false),
            name: copy.lastPathComponent,
            branch: "drakkar/\(copy.lastPathComponent)",
            base: "HEAD",
            parent: parent.path(percentEncoded: false),
            createdBy: createdBy,
            agentName: copy.lastPathComponent
        )
        try await WorktreeMarkerStore(git: TempRepository.client).write(marker, in: copy)
    }

    @Test("The agent roots on disk that git ignores are named; an unignored or missing one is not")
    func ignoredAgentRoots() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try await repo.commitAll("init")
        #expect(await tools.ignoredAgentRoots(in: repo.url) == [])

        try repo.write("CLAUDE.md", "rules\n")
        try repo.write(".claude/skills/build/SKILL.md", "skill\n")
        try repo.write("CLAUDE.local.md", "mine\n")
        #expect(await tools.ignoredAgentRoots(in: repo.url) == ["CLAUDE.md", ".claude"])

        try repo.write(".gitignore", "CLAUDE.md\n.claude/\nCLAUDE.local.md\n")
        #expect(await tools.ignoredAgentRoots(in: repo.url) == ["CLAUDE.md", ".claude", "CLAUDE.local.md"])
    }

    @Test("Ignored folders the copy list misses are named as on disk, sized without following links")
    func notCopied() async throws {
        let repo = try await project()
        let missed = await tools.notCopied(in: repo.url, copy: WorkspaceConfig.defaultCopy)
        #expect(
            missed == [
                NotCopiedEntry(name: "Vendor", isFolder: true, bytes: 150),
                NotCopiedEntry(name: "node_modules", isFolder: true, bytes: 1),
            ]
        )

        let rest = await tools.notCopied(in: repo.url, copy: ["vendor/", "/node_modules"])
        #expect(rest == [NotCopiedEntry(name: ".env", isFolder: false, bytes: 6)])
        #expect(await tools.notCopied(in: repo.url, copy: ["Vendor/", "node_modules/", ".env"]).isEmpty)
    }

    @Test("A part of a folder in the copy list leaves the folder not copied")
    func partlyCopied() async throws {
        let repo = try await project()
        let missed = await tools.notCopied(in: repo.url, copy: ["Vendor/sub/", "node_modules/", ".env"])
        #expect(missed.map(\.name) == ["Vendor"])
    }

    @Test("Sizes not counted within the budget are left out, the entries stay")
    func sizeBudget() async throws {
        let repo = try await project()
        let hurried = LocalWorkspaceFileTools(runner: TempRepository.runner, sizeBudget: .zero)
        let missed = await hurried.notCopied(in: repo.url, copy: [])
        #expect(missed.map(\.name) == ["Vendor", "node_modules", ".env"])
        #expect(missed.allSatisfy { $0.bytes == nil })
    }

    @Test("A project without the usual folders, or outside git, misses nothing")
    func nothingMissed() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        #expect(await tools.notCopied(in: repo.url, copy: []).isEmpty)

        let plain = try await TempRepository(initialise: false)
        try plain.write("vendor/a.txt", "a")
        #expect(await tools.notCopied(in: plain.url, copy: []).isEmpty)
    }

    @Test("An agent's copy gets the copy list from the workspace it was made from")
    func copyIntoAgentCopy() async throws {
        let repo = try await project()
        let workspace = try await worktree("ws-1", of: repo)
        try repo.write("Vendor/a.txt", "the workspace's", in: workspace)
        try repo.write(".env", "KEY=ws\n", in: workspace)
        let copy = try await worktree("agent-1", of: repo, from: workspace)
        try await markCopy(copy, parent: workspace, of: repo)

        let result = try await tools.copyIntoAgentCopy(
            AgentCopyFiles(copy: copy, project: repo.url, patterns: ["vendor/", ".env"])
        )
        #expect(result.failures.isEmpty)
        #expect(result.copied.files == 2)
        #expect(repo.read("Vendor/a.txt", in: copy) == "the workspace's")
        #expect(repo.read(".env", in: copy) == "KEY=ws\n")
        #expect(!repo.exists("node_modules", in: copy))
    }

    @Test("A folder that is not the hook's copy in this project gets nothing")
    func refusesOtherFolders() async throws {
        let repo = try await project()
        let patterns = ["vendor/", ".env"]
        func refused(_ copy: URL, project: URL? = nil) async -> Bool {
            do {
                _ = try await tools.copyIntoAgentCopy(
                    AgentCopyFiles(copy: copy, project: project ?? repo.url, patterns: patterns)
                )
                return false
            } catch let error as WorktreeError {
                return error == .notAWorkspace(copy)
            } catch {
                return false
            }
        }

        #expect(await refused(repo.url))
        let unmarked = try await worktree("agent-1", of: repo)
        #expect(await refused(unmarked))
        let workspace = try await worktree("ws-1", of: repo)
        try await markCopy(workspace, parent: repo.url, of: repo, createdBy: .user)
        #expect(await refused(workspace))

        let copy = try await worktree("agent-2", of: repo)
        try await markCopy(copy, parent: repo.url, of: repo)
        let other = try await TempRepository()
        try other.write("README.md", "other\n")
        try await other.commitAll("init")
        #expect(await refused(copy, project: other.url))

        let forged = repo.sibling("forged")
        try FileManager.default.createDirectory(at: forged, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: copy.appending(path: ".git"), to: forged.appending(path: ".git"))
        #expect(await refused(forged))

        let plain = repo.sibling("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        #expect(await refused(plain))
        for folder in [unmarked, workspace, copy, forged, plain] {
            #expect(!repo.exists(".env", in: folder))
        }
    }
}
