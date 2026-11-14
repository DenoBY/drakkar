import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Workspace file tools", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorkspaceFileToolsTests {
    private let tools = LocalWorkspaceFileTools(
        git: TempRepository.client,
        settings: WorkspaceSettingsDisk(log: SilentLog(), git: TempRepository.client)
    )

    /// A repository that ignores the usual heavy folders, with `Vendor/` (150 bytes and a link out),
    /// `node_modules/`, `.env` and an unignored `.venv/` on disk.
    static func project() async throws -> TempRepository {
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
        let repo = try await Self.project()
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
        let repo = try await Self.project()
        let missed = await tools.notCopied(in: repo.url, copy: ["Vendor/sub/", "node_modules/", ".env"])
        #expect(missed.map(\.name) == ["Vendor"])
    }

    @Test("Sizes not counted within the budget are left out, the entries stay")
    func sizeBudget() async throws {
        let repo = try await Self.project()
        let hurried = LocalWorkspaceFileTools(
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

    @Test("Files of .drakkar/ outside workspace/, tracked or not, are no facts of the folder")
    func otherFilesAreNoFacts() async throws {
        let repo = try await Self.project()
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
