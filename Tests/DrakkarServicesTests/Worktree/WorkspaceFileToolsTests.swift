import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Workspace file tools", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorkspaceFileToolsTests {
    private let tools = LocalWorkspaceFileTools(
        runner: TempRepository.runner,
        git: TempRepository.client,
        settings: WorkspaceSettingsDisk(log: SilentLog(), git: TempRepository.client)
    )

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

    @Test("The paths git ignores are named, nested ones too; a tracked, unignored or folder-only missing one is not")
    func ignoredPaths() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n.claude/\ndocs/private/\n")
        try repo.write("docs/readme.md", "readme\n")
        try await repo.commitAll("init")
        let asked = ["CLAUDE.md", ".claude", "CLAUDE.local.md", "docs/private", "docs/readme.md"]
        // A folder-only rule matches no folder that is not there yet.
        #expect(await tools.ignoredPaths(asked, in: repo.url) == ["CLAUDE.md"])

        try repo.write(".claude/skills/build/SKILL.md", "skill\n")
        try repo.write("docs/private/notes.md", "notes\n")
        try repo.write("CLAUDE.local.md", "mine\n")
        #expect(await tools.ignoredPaths(asked, in: repo.url) == ["CLAUDE.md", ".claude", "docs/private"])
        #expect(await tools.ignoredPaths([], in: repo.url) == [])
    }

    @Test("Ignored folders the copy list misses are named as on disk, sized without following links")
    func notCopied() async throws {
        let repo = try await project()
        let missed = await tools.notCopied(in: repo.url, copy: AgentAdapters.registry.defaultCopy)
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
        let hurried = LocalWorkspaceFileTools(
            runner: TempRepository.runner,
            git: TempRepository.client,
            settings: WorkspaceSettingsDisk(log: SilentLog(), git: TempRepository.client, sizeBudget: .zero)
        )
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

    @Test("A copied glob names only the files git sees: a tracked or ignored match is not one")
    func visibleCopyGlob() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", ".env.local\n")
        try repo.write(".env.example", "KEY=\n")
        try await repo.commitAll("init")
        try repo.write(".env.testing", "KEY=test\n")
        try repo.write(".env.local", "KEY=mine\n")
        #expect(await tools.visibleCopyPaths([".env*"], in: repo.url) == [".env*": [".env.testing"]])

        try await tools.ignoreOnThisMac(".env.testing", in: repo.url)
        let exclude = try String(contentsOf: repo.url.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.hasSuffix("\n/.env.testing\n"))
        #expect(await tools.visibleCopyPaths([".env*"], in: repo.url) == [:])
        #expect(try await repo.git("ls-files", "--others", "--exclude-standard").isEmpty)
    }

    @Test("A copied line without a slash finds its name at any depth; a line of one path is a match too")
    func visibleCopyDepth() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("sub/.env", "KEY=1\n")
        try repo.write("notes/todo.md", "todo\n")
        try repo.write("config/app.local.php", "<?php\n")
        let found = await tools.visibleCopyPaths([".env", "notes/", "config/*.local.php", "missing"], in: repo.url)
        #expect(found == [".env": ["sub/.env"], "notes/": ["notes/"], "config/*.local.php": ["config/app.local.php"]])
    }

    @Test("A ! line keeps its files out of the others', and has none of its own")
    func visibleCopyNegation() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write(".env.testing", "KEY=test\n")
        try repo.write(".env.local", "KEY=mine\n")
        let found = await tools.visibleCopyPaths([".env*", "!.env.local"], in: repo.url)
        #expect(found == [".env*": [".env.testing"]])
    }

    @Test("A folder git tracks files in gives its untracked files; a line inside a folder copied whole finds its own")
    func visibleCopyFolders() async throws {
        let repo = try await TempRepository()
        try repo.write("docs/readme.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("docs/draft.md", "draft\n")
        try repo.write("notes/a.md", "a\n")
        try repo.write("notes/b.md", "b\n")
        let found = await tools.visibleCopyPaths(["docs/", "notes/", "notes/a.md"], in: repo.url)
        #expect(found == ["docs/": ["docs/draft.md"], "notes/": ["notes/"], "notes/a.md": ["notes/a.md"]])
        #expect(WorkspaceCopier.shared(["notes/"], with: ["notes/a.md", "other"]) == ["notes/a.md"])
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

    @Test("An agent's copy leaves out what its workspace's git sees of a copied line waiting for Allow")
    func markedLineIntoAgentCopy() async throws {
        let repo = try await project()
        let workspace = try await worktree("ws-1", of: repo)
        try repo.write(".env", "KEY=ws\n", in: workspace)
        try repo.write(".env.testing", "TEST=ws\n", in: workspace)
        let copy = try await worktree("agent-1", of: repo, from: workspace)
        try await markCopy(copy, parent: workspace, of: repo)

        let result = try await tools.copyIntoAgentCopy(
            AgentCopyFiles(copy: copy, project: repo.url, patterns: [".env*"], marked: [".env*"])
        )
        #expect(result.failures.isEmpty)
        #expect(repo.read(".env", in: copy) == "KEY=ws\n")
        #expect(!repo.exists(".env.testing", in: copy))

        // The workspace's own .gitignore decides, not the main checkout's.
        try repo.write(".gitignore", "vendor/\nnode_modules/\n.env\n.env.testing\n", in: workspace)
        let second = try await worktree("agent-2", of: repo, from: workspace)
        try await markCopy(second, parent: workspace, of: repo)
        _ = try await tools.copyIntoAgentCopy(
            AgentCopyFiles(copy: second, project: repo.url, patterns: [".env*"], marked: [".env*"])
        )
        #expect(repo.read(".env.testing", in: second) == "TEST=ws\n")
    }

    @Test("An agent's copy gets its workspace's .drakkar/workspace/ that git does not track, even with an empty list")
    func drakkarFolderIntoAgentCopy() async throws {
        let repo = try await project()
        let workspace = try await worktree("ws-1", of: repo)
        try repo.write(".drakkar/workspace/serve.sh", "serve ws\n", in: workspace)
        try repo.write(".drakkar/workspace/lib/x.sh", "lib\n", in: workspace)
        try repo.write(".drakkar/workspace/serve.sh", "serve main\n")
        let copy = try await worktree("agent-1", of: repo, from: workspace)
        try await markCopy(copy, parent: workspace, of: repo)

        // A `.drakkar/workspace/` pattern in the list changes nothing: the folder comes once, from the workspace.
        let result = try await tools.copyIntoAgentCopy(
            AgentCopyFiles(copy: copy, project: repo.url, patterns: [".drakkar/workspace/"])
        )
        #expect(result.failures.isEmpty)
        #expect(repo.read(".drakkar/workspace/serve.sh", in: copy) == "serve ws\n")
        #expect(repo.read(".drakkar/workspace/lib/x.sh", in: copy) == "lib\n")

        let second = try await worktree("agent-2", of: repo, from: workspace)
        try await markCopy(second, parent: workspace, of: repo)
        _ = try await tools.copyIntoAgentCopy(AgentCopyFiles(copy: second, project: repo.url, patterns: []))
        #expect(repo.read(".drakkar/workspace/serve.sh", in: second) == "serve ws\n")
    }

    @Test("An agent's copy gets .drakkar/workspace/ and nothing else of .drakkar/, also when the branch has the rest")
    func otherFilesStayOutOfAgentCopy() async throws {
        let repo = try await project()
        try repo.write(".drakkar/automations/tracked.md", "tracked\n")
        try await repo.commitAll("automations")
        let workspace = try await worktree("ws-1", of: repo)
        try repo.write(".drakkar/workspace/serve.sh", "serve\n", in: workspace)
        try repo.write(".drakkar/automations/PROMPT.md", "prompt\n", in: workspace)
        let copy = try await worktree("agent-1", of: repo, from: workspace)
        try await markCopy(copy, parent: workspace, of: repo)

        let result = try await tools.copyIntoAgentCopy(AgentCopyFiles(copy: copy, project: repo.url, patterns: []))
        #expect(result.failures.isEmpty)
        #expect(repo.read(".drakkar/workspace/serve.sh", in: copy) == "serve\n")
        #expect(repo.read(".drakkar/automations/tracked.md", in: copy) == "tracked\n")
        #expect(!repo.exists(".drakkar/automations/PROMPT.md", in: copy))
    }

    @Test("Files of .drakkar/ outside workspace/, tracked or not, are no facts of the folder")
    func otherFilesAreNoFacts() async throws {
        let repo = try await project()
        try repo.write(".drakkar/automations/PROMPT.md", "prompt\n")
        try repo.write(".drakkar/automations/tracked.md", "tracked\n")
        try await repo.git("add", ".drakkar/automations/tracked.md")
        #expect(await tools.drakkarFolder(in: repo.url) == DrakkarFolderFiles())

        try repo.write(".drakkar/workspace/a.sh", "a\n")
        #expect(
            await tools.drakkarFolder(in: repo.url)
                == DrakkarFolderFiles(scripts: ["a.sh"], hasFiles: true, isTracked: false)
        )
    }

    @Test("A .drakkar/workspace/ the branch tracks stays the branch's in an agent's copy")
    func trackedDrakkarFolderStays() async throws {
        let repo = try await project()
        try repo.write(".drakkar/workspace/setup.sh", "committed\n")
        try await repo.commitAll("scripts")
        let workspace = try await worktree("ws-1", of: repo)
        try repo.write(".drakkar/workspace/setup.sh", "edited in ws\n", in: workspace)
        try repo.write(".drakkar/workspace/new.sh", "new\n", in: workspace)
        let copy = try await worktree("agent-1", of: repo, from: workspace)
        try await markCopy(copy, parent: workspace, of: repo)

        _ = try await tools.copyIntoAgentCopy(AgentCopyFiles(copy: copy, project: repo.url, patterns: []))
        #expect(repo.read(".drakkar/workspace/setup.sh", in: copy) == "committed\n")
        #expect(!repo.exists(".drakkar/workspace/new.sh", in: copy))
    }

    @Test(".drakkar/workspace/ facts: its scripts, and whether git tracks any file or workspace.json")
    func drakkarFolderFacts() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        #expect(await tools.drakkarFolder(in: repo.url) == DrakkarFolderFiles())

        try repo.write(".drakkar/workspace/teardown.sh", "down\n")
        try repo.write(".drakkar/workspace/lib.sh", "lib\n")
        try repo.write(".drakkar/workspace/workspace.json", "{}\n")
        #expect(
            await tools.drakkarFolder(in: repo.url)
                == DrakkarFolderFiles(
                    scripts: ["lib.sh", "teardown.sh"],
                    hasFiles: true,
                    isTracked: false,
                    hasConfig: true
                )
        )

        try await repo.git("add", ".drakkar/workspace/lib.sh")
        let staged = await tools.drakkarFolder(in: repo.url)
        #expect(staged.isTracked == true && !staged.isConfigTracked && !staged.isUntracked)
        try await repo.git("add", ".drakkar/workspace/workspace.json")
        #expect(await tools.drakkarFolder(in: repo.url).isConfigTracked)

        let finder = try await TempRepository()
        try finder.write(".drakkar/workspace/.DS_Store", "finder\n")
        #expect(await tools.drakkarFolder(in: finder.url) == DrakkarFolderFiles())

        let plain = try await TempRepository(initialise: false)
        try plain.write(".drakkar/workspace/a.sh", "a\n")
        #expect(await tools.drakkarFolder(in: plain.url).isTracked == nil)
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

    @Test("When the synced files cannot be linked, the copy gets nothing and says so: the hook links them")
    func linksFailed() async throws {
        let repo = try await project()
        try repo.write(".gitignore", "vendor/\nnode_modules/\n.env\nCLAUDE.md\n.claude\n")
        try await repo.commitAll("ignore")
        try repo.write("CLAUDE.md", "rules\n")
        try repo.write(".claude/settings.local.json", "{}\n")
        let copy = try await worktree("agent-1", of: repo)
        try await markCopy(copy, parent: repo.url, of: repo)
        let tools = LocalWorkspaceFileTools(
            runner: NoShellRunner(TempRepository.runner),
            git: TempRepository.client,
            settings: WorkspaceSettingsDisk(log: SilentLog())
        )

        for reused in [false, true] {
            await #expect(throws: WorktreeError.syncedFilesNotLinked(copy)) {
                try await tools.copyIntoAgentCopy(
                    AgentCopyFiles(
                        copy: copy,
                        project: repo.url,
                        patterns: [".env", ".claude/settings.local.json"],
                        synced: ClaudeAgent.files.roots,
                        reused: reused
                    )
                )
            }
        }
        // Room left for the hook's links: nothing at the roots, nothing copied.
        for path in ["CLAUDE.md", ".claude", ".env"] {
            #expect(!repo.exists(path, in: copy), "\(path)")
        }
    }
}

/// Runs every program but `/bin/sh`, which never starts.
final class NoShellRunner: ProcessRunner {
    private let inner: any ProcessRunner

    init(_ inner: any ProcessRunner) {
        self.inner = inner
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        guard request.executable != "/bin/sh" else {
            throw ProcessError.launchFailed(executable: request.executable, reason: "not started")
        }
        return try await inner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        inner.stream(request)
    }
}
