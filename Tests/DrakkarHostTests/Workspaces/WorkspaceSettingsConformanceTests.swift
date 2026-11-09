import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `workspace.settings.*`: what every host reads and writes of a project's workspace settings the same.
extension HostConformanceTests {
    /// A project folder with `workspace.json` holding `config`, a script beside it and `.worktreeinclude`.
    private func settingsProject(config: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-conformance-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: WorkspaceConfig.folderPath, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(config.utf8).write(to: folder.appending(path: "workspace.json"))
        try Data("echo hi\n".utf8).write(to: folder.appending(path: "setup.sh"))
        try Data(".env\n".utf8).write(to: root.appending(path: ".worktreeinclude"))
        return root
    }

    @Test(arguments: HostKind.allCases)
    func workspaceSettingsAreReadAndWrittenOnTheHost(kind: HostKind) async throws {
        let host = kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let settings = HostWorkspaceSettings(client: client)
        let config = #"{"setup": "make up", "ports": {"web": 3000}}"#
        let root = try settingsProject(config: config)
        defer { try? FileManager.default.removeItem(at: root) }

        let files = try await settings.files(of: root, copyListFiles: [".worktreeinclude", ".missing"])
        #expect(files.config == Data(config.utf8))
        #expect(files.copyList == .init(file: ".worktreeinclude", text: ".env\n"))
        #expect(files.present == [WorkspaceConfig.relativePath, ".worktreeinclude"])
        // The digest of "echo hi\n".
        #expect(
            files.scripts == [
                ".drakkar/workspace/setup.sh": "ab08508fdf5ca4da5c4995987bc41c56c048aaa5eeb046417ae4049b7d40286e"
            ]
        )

        var deliveries = await client.events([.workspaces]).makeAsyncIterator()
        guard case .snapshot = try await deliveries.next() else {
            Issue.record("No snapshot first")
            return
        }
        let written = try await settings.write(
            .replace(WorkspaceConfigEdit(setup: .set("npm ci")), expecting: files.config),
            in: root
        )
        let read = try await settings.files(of: root, copyListFiles: [])
        #expect(read.config == written)
        #expect(try WorkspaceConfig.decode(try #require(written)).setup == "npm ci")
        guard case .event(let event) = try await deliveries.next() else {
            Issue.record("No event of the save")
            return
        }
        #expect(event.topic == .workspaces)
        #expect(event.key == root.path(percentEncoded: false))

        // What the host refuses comes back as it threw it.
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await settings.write(.remove(expecting: files.config ?? Data()), in: root)
        }
        await #expect(throws: WorkspaceFilesError.configExists) {
            try await settings.write(.create(WorkspaceConfig(setup: "other")), in: root)
        }
        try await settings.write(.remove(expecting: try #require(written)), in: root)
        #expect(try await settings.files(of: root, copyListFiles: []).present.isEmpty)
    }

    @Test(arguments: HostKind.allCases)
    func infoExcludeAndTheScriptsFolderAreReadAndEditedOnTheHost(kind: HostKind) async throws {
        let host = kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let settings = HostWorkspaceSettings(client: client)
        let root = try settingsProject(config: "{}")
        defer { try? FileManager.default.removeItem(at: root) }
        let exclude = root.appending(path: "git/info/exclude")
        try FileManager.default.createDirectory(
            at: exclude.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        try await settings.edit(.drakkarFolder(excluded: true), excludeFile: exclude)
        try await settings.edit(.folder(".worktrees"), excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "/.drakkar/workspace/\n/.worktrees/\n")
        #expect(
            try await settings.excludedDrakkarFolder(excludeFile: exclude)
                == ExcludedDrakkarFolder(isExcluded: true, byOwnLine: false)
        )
        await #expect(throws: WorkspaceFilesError.self) {
            try await settings.edit(.path("a\nb"), excludeFile: exclude)
        }
        #expect(
            try await settings.copyMatches([".worktreeinclude", "*.md"], in: root) == [
                ".worktreeinclude": .file, "*.md": .notFound,
            ]
        )
        #expect(
            try await settings.drakkarFolderFiles(in: root) == [
                ".drakkar/workspace/setup.sh", ".drakkar/workspace/workspace.json",
            ]
        )
    }

    @Test(arguments: HostKind.allCases)
    func whatGitSeesAndNewWorkspacesMissAreToldByTheHost(kind: HostKind) async throws {
        try #require(TempRepository.gitAvailable)
        let host = kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let settings = HostWorkspaceSettings(client: client)
        let repo = try await TempRepository()
        try repo.write(".gitignore", "vendor/\nnode_modules/\nCLAUDE.md\n")
        try repo.write("AGENTS.md", "agents\n")
        try await repo.commitAll("init")
        try repo.write("vendor/a.txt", String(repeating: "a", count: 100))
        try repo.write("node_modules/pkg/index.js", "x")
        try repo.write("CLAUDE.md", "rules\n")
        try repo.write("CLAUDE.local.md", "mine\n")

        let missed = try await settings.notCopied(in: repo.url, copy: ["node_modules/"])
        #expect(missed == [NotCopiedEntry(name: "vendor", isFolder: true, bytes: 100)])
        #expect(
            try await settings.visibleToGit(["CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", "gone.md"], in: repo.url)
                == ["CLAUDE.local.md"]
        )
    }
}
