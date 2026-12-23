import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The Files tree on the real loader: git and the disk of a temporary repository, nothing faked.
@MainActor
@Suite("Files tree on a real repository", .serialized)
struct RealDiskTreeTests {
    /// Without the user's config: hooks and signing on the Mac do not change what the tests see.
    private static let runner: SystemProcessRunner = {
        var environment = TestEnvironment.inherited
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        return SystemProcessRunner(environment: environment)
    }()

    /// A git repository in a temporary folder with a commit, a change, a new file and an ignored folder.
    private static func makeRepository() async throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-tree-\(UUID().uuidString)/my project", directoryHint: .isDirectory)
        let manager = FileManager.default
        for folder in ["app/Http", "vendor/laravel"] {
            try manager.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        let files = [
            "app/Http/Kernel.php": "<?php\n", "composer.json": "{}\n", "README.md": "# x\n",
            ".gitignore": "/vendor\n", "vendor/laravel/x.php": "<?php\n",
        ]
        for (path, text) in files { try Data(text.utf8).write(to: root.appending(path: path)) }
        for arguments in [
            ["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"],
        ] {
            let request = ProcessRequest(executable: "git", arguments: arguments, currentDirectory: root)
            let result = try await runner.run(request)
            #expect(result.succeeded, "\(result.stderrText)")
        }
        try Data("{\"a\":1}\n".utf8).write(to: root.appending(path: "composer.json"))
        try Data("new\n".utf8).write(to: root.appending(path: "NEW.md"))
        return root
    }

    @Test("Opening Files on a repository lists the root at once, its changes coloured")
    func rootRowsOnOpen() async throws {
        let root = try await Self.makeRepository()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let git = CLIGitClient(runner: Self.runner)
        let harness = Harness(root: root, client: git)
        let project = await harness.open()
        let services = FilesServices(
            files: DiskFiles(runner: Self.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let store = FilesStore(project: project, services: services)
        store.start()
        #expect(await eventually { store.listings[store.copyPath]?.isLoaded == true && !store.rows.isEmpty })
        // `vendor` is ignored and excluded: only the eye shows it.
        #expect(store.rows.map(\.name) == ["app", ".gitignore", "composer.json", "NEW.md", "README.md"])
        store.toggleExcludedShown()
        #expect(store.rows.map(\.name) == ["app", "vendor", ".gitignore", "composer.json", "NEW.md", "README.md"])
        #expect(store.rows.first { $0.name == "vendor" }?.mark == .ignored)

        // Expand all reads several folders in one go; each of them must come back.
        store.expandAll()
        #expect(await eventually { store.rows.contains { $0.path == "app/Http/Kernel.php" } })

        let changed = store.rows.filter { $0.mark?.isChange == true }
        #expect(changed.map(\.name) == ["composer.json", "NEW.md"])
    }

    @Test("Find in files reads ignored files, never the workspaces folder, and an excluded folder only as asked")
    func searchesIgnoredNotExcluded() async throws {
        let root = try await Self.makeRepository()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let manager = FileManager.default
        for folder in [".claude/skills", ".worktrees/stale"] {
            try manager.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data("/.claude\n/.env\n/vendor\n".utf8).write(to: root.appending(path: ".gitignore"))
        let files = [
            ".env": "needle\n", ".claude/skills/a.md": "needle\n", "app/needle.txt": "needle\n",
            "vendor/laravel/x.php": "needle\n", ".worktrees/stale/note.txt": "needle\n",
        ]
        for (path, text) in files { try Data(text.utf8).write(to: root.appending(path: path)) }
        let harness = Harness(root: root, client: CLIGitClient(runner: Self.runner))
        let project = await harness.open()
        let services = FilesServices(
            files: DiskFiles(runner: Self.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let store = FilesStore(project: project, services: services)
        store.start()
        #expect(await eventually { store.listings[store.copyPath]?.isLoaded == true })
        let search = store.search
        search.timeLimit = .seconds(600)
        search.query = TextQuery("needle")
        await search.run()
        #expect(Set(search.hits.map(\.path)) == [".env", ".claude/skills/a.md", "app/needle.txt"])

        // An excluded folder as the scope is searched without the box.
        search.scope = .folder("vendor")
        #expect(search.searchesExcluded)
        await search.run()
        #expect(search.hits.map(\.path) == ["vendor/laravel/x.php"])

        search.scope = .project
        search.includesExcluded = true
        await search.run()
        #expect(
            Set(search.hits.map(\.path)) == [".env", ".claude/skills/a.md", "app/needle.txt", "vendor/laravel/x.php"]
        )
    }

    @Test("Git › Add to .git/info/exclude ignores a new file with its own line, says so, and colours its row ignored")
    func addToExclude() async throws {
        let root = try await Self.makeRepository()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let harness = Harness(root: root, client: CLIGitClient(runner: Self.runner))
        let project = await harness.open()
        let services = FilesServices(
            files: DiskFiles(runner: Self.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let store = FilesStore(project: project, services: services)
        store.start()
        #expect(await eventually { store.listings[store.copyPath]?.isLoaded == true && !store.rows.isEmpty })
        #expect(store.ignore(of: "NEW.md", isFolder: false) == .available)
        #expect(store.ignore(of: "README.md", isFolder: false) == .tracked)
        #expect(store.ignore(of: "app", isFolder: true) == .tracked)
        #expect(store.ignore(of: "vendor", isFolder: true) == .ignored)
        #expect(await store.ignoreRule(of: "vendor") == IgnoreRule(source: ".gitignore", line: 1, pattern: "/vendor"))
        #expect(store.ignoreLine(of: "NEW.md", isFolder: false) == "/NEW.md")

        await store.addToIgnore("NEW.md", isFolder: false, file: .exclude)
        let exclude = try String(contentsOf: root.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.hasSuffix("\n/NEW.md\n"))
        let branch = try #require(project.main.branch)
        #expect(project.notice == .ignoreAdded(IgnoreAddedNotice(file: .exclude, branch: branch, line: "/NEW.md")))
        #expect(store.rows.first { $0.name == "NEW.md" }?.mark == .ignored)
        #expect(store.ignore(of: "NEW.md", isFolder: false) == .ignored)
        #expect(await store.ignoreRule(of: "NEW.md")?.source == ".git/info/exclude")

        // A tracked file is refused, with nothing written.
        await store.addToIgnore("README.md", isFolder: false, file: .gitignore)
        #expect(project.notice == .failure(title: "Not added to .gitignore", detail: IgnoreWords.tracked))
        #expect(try String(contentsOf: root.appending(path: ".gitignore"), encoding: .utf8) == "/vendor\n")
    }
}
