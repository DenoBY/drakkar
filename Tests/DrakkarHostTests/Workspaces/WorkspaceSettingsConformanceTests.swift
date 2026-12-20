import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `workspace.settings.*`: what every host reads and writes of a project's workspace settings the same.
extension HostSuites.HostConformanceTests {
    /// A project folder on `disk` with `workspace.json` holding `config`, a script beside it and `.worktreeinclude`.
    private func settingsProject(config: String, on disk: any TestDisk) async throws -> URL {
        let root = try await disk.makeFolder(named: "drakkar-conformance")
        let folder = root.appending(path: WorkspaceConfig.folderPath, directoryHint: .isDirectory)
        try await disk.write([
            (folder.appending(path: "workspace.json"), Data(config.utf8)),
            (folder.appending(path: "setup.sh"), Data("echo hi\n".utf8)),
            (root.appending(path: ".worktreeinclude"), Data(".env\n".utf8)),
        ])
        return root
    }

    @Test(arguments: HostKind.allCases)
    func workspaceSettingsAreReadAndWrittenOnTheHost(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let settings = HostWorkspaceSettings(client: client)
        let config = #"{"setup": "make up", "ports": {"web": 3000}}"#
        let root = try await settingsProject(config: config, on: host.disk)
        defer { if host.disk is LocalDisk { try? FileManager.default.removeItem(at: root) } }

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
        // A Linux machine's daemon serves the other tests too: their changes of workspaces come on the same topic.
        var saved: HostEvent?
        while saved == nil, case .event(let event) = try await deliveries.next() {
            if event.key == root.path(percentEncoded: false) { saved = event }
        }
        #expect(try #require(saved, "No event of the save").topic == .workspaces)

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
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let settings = HostWorkspaceSettings(client: client)
        let root = try await settingsProject(config: "{}", on: host.disk)
        defer { if host.disk is LocalDisk { try? FileManager.default.removeItem(at: root) } }
        let exclude = root.appending(path: "git/info/exclude")
        try await host.disk.makeFolders(exclude.deletingLastPathComponent())

        try await settings.edit(.drakkarFolder(excluded: true), excludeFile: exclude)
        try await settings.edit(.folder(".worktrees"), excludeFile: exclude)
        let excluded = String(validating: try await host.disk.read(exclude), as: UTF8.self)
        #expect(excluded == "/.drakkar/workspace/\n/.worktrees/\n")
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
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let settings = HostWorkspaceSettings(client: client)
        let repo = try await repository(with: HostGitClient(client: client), on: host)
        try await repo.write([(".gitignore", "vendor/\nnode_modules/\nCLAUDE.md\n"), ("AGENTS.md", "agents\n")])
        try await repo.git("add", ".gitignore", "AGENTS.md")
        try await repo.git("commit", "-q", "-m", "Ignored files")
        try await repo.write([
            ("vendor/a.txt", String(repeating: "a", count: 100)), ("node_modules/pkg/index.js", "x"),
            ("CLAUDE.md", "rules\n"), ("CLAUDE.local.md", "mine\n"),
        ])

        let missed = try await settings.notCopied(in: repo.repository, copy: ["node_modules/"])
        #expect(missed == [NotCopiedEntry(name: "vendor", isFolder: true, bytes: 100)])
        #expect(
            try await settings.visibleToGit(
                ["CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", "gone.md"],
                in: repo.repository
            ) == ["CLAUDE.local.md"]
        )
    }
}
