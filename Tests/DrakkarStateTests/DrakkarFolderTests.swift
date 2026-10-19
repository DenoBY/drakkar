import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// `.drakkar/` beside the workspace settings: kept out of git on this Mac, the choice on the way to the
/// project, the way back, and what the agent's tool says about it (`WorkspaceSettings.dc.html`).
@Suite("The .drakkar folder")
@MainActor
struct DrakkarFolderTests {
    /// What the user had in `info/exclude` before; it stays.
    private static let ownLines = "# mine\n*.log\n"
    /// `info/exclude` once the project opened: the user's lines and the agents' worktrees.
    private static let opened = ownLines + "/.claude/worktrees/\n"

    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        var app: AppStore { harness.store }
        var root: URL { project.project.root }

        var exclude: String {
            (try? String(contentsOf: root.appending(path: ".git/info/exclude"), encoding: .utf8)) ?? ""
        }
    }

    /// A repository with one commit, `info/exclude` holding the user's own lines, and the given files.
    private func repository(_ files: [String: String] = [:], committed: [String: String] = [:]) async throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-folder-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git(["init", "-q"], in: root)
        try write("README.md", "readme\n", in: root)
        for (path, text) in committed { try write(path, text, in: root) }
        try await git(["add", "-A"], in: root)
        try await git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "init"], in: root)
        try write(".git/info/exclude", Self.ownLines, in: root)
        for (path, text) in files { try write(path, text, in: root) }
        return root
    }

    private func open(_ root: URL, preferences: (inout ProjectPreferences) -> Void = { _ in }) async -> Fixture {
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences(preferences)
        return Fixture(harness: harness, project: project)
    }

    private static let scripts = [
        ".drakkar/setup.sh": "setup\n", ".drakkar/teardown.sh": "down\n", ".drakkar/serve.sh": "serve\n",
        ".drakkar/lib.sh": "lib\n",
    ]

    // MARK: - This Mac

    @Test(
        "Opening a project like primrose keeps .drakkar/ out of git; the user's lines and a hand-added .drakkar/ row go"
    )
    func primrose() async throws {
        let root = try await repository(Self.scripts)
        let fixture = await open(root) { entry in
            entry.setupCommand = ".drakkar/setup.sh"
            entry.teardownCommand = ".drakkar/teardown.sh"
            entry.copyPaths = [".env*", ".drakkar/", "vendor/"]
        }
        #expect(await eventually { fixture.exclude == Self.opened + "/.drakkar/\n" }, "\(fixture.exclude)")
        #expect(fixture.project.workspaceSettings().copy == [".env*", "vendor/"])
        let folder = await fixture.project.drakkarFolder()
        #expect(folder.scripts == ["lib.sh", "serve.sh", "setup.sh", "teardown.sh"] && folder.isUntracked)
    }

    @Test("Nothing is added when git tracks a file in .drakkar/, when there is no folder, or in the project's file")
    func notExcluded() async throws {
        let tracked = await open(
            try await repository([".drakkar/new.sh": "new\n"], committed: [".drakkar/old.sh": "old\n"])
        )
        await tracked.project.keepDrakkarFolderOutOfGit()
        #expect(tracked.exclude == Self.opened)

        let missing = await open(try await repository())
        await missing.project.keepDrakkarFolderOutOfGit()
        #expect(missing.exclude == Self.opened)

        var files = Self.scripts
        files[WorkspaceConfig.relativePath] = #"{"setup": ".drakkar/setup.sh"}"#
        let inProject = await open(try await repository(files))
        await inProject.project.keepDrakkarFolderOutOfGit()
        #expect(inProject.exclude == Self.opened)
    }

    @Test("Once git tracks a file in .drakkar/, the exact line Drakkar wrote goes; the user's own .drakkar line stays")
    func trackedDropsDrakkarLine() async throws {
        let fixture = await open(
            try await repository([".drakkar/new.sh": "new\n"], committed: [".drakkar/old.sh": "old\n"])
        )
        try write(".git/info/exclude", Self.opened + "/.drakkar/\n.drakkar\n", in: fixture.root)
        await fixture.project.keepDrakkarFolderOutOfGit()
        #expect(fixture.exclude == Self.opened + ".drakkar\n")
    }

    // MARK: - This Mac → Project → This Mac

    @Test("Move settings to the project? starts on Committed, or on Kept local after a Kept local round trip")
    func movingStartsWhereItWas() async throws {
        let fixture = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/setup.sh" }
        #expect(await eventually { fixture.exclude.contains("/.drakkar/") })
        #expect(await fixture.project.movingFolderSharing() == .committed)

        #expect(await fixture.project.saveWorkspaceFile(sharing: .keptLocal))
        #expect(await fixture.project.moveWorkspaceSettingsToThisMac())
        #expect(await fixture.project.movingFolderSharing() == .keptLocal)
        #expect(await fixture.project.saveWorkspaceFile(sharing: await fixture.project.movingFolderSharing()))
        #expect(fixture.exclude == Self.opened + "/.drakkar/\n")

        #expect(await fixture.project.setWorkspaceFileSharing(.committed))
        #expect(await fixture.project.movingFolderSharing() == .committed)
    }

    @Test("A .drakkar line of the user's own makes the move start on Kept local")
    func ownLineStartsKeptLocal() async throws {
        let fixture = await open(try await repository(Self.scripts))
        try write(".git/info/exclude", Self.opened + ".drakkar/\n", in: fixture.root)
        #expect(await fixture.project.movingFolderSharing() == .keptLocal)
    }

    @Test("Move to the project, Committed: the line Drakkar added goes, so workspace.json and the scripts show")
    func moveCommitted() async throws {
        let fixture = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/setup.sh" }
        #expect(await eventually { fixture.exclude.contains("/.drakkar/") })
        #expect(await fixture.project.saveWorkspaceFile(sharing: .committed))
        #expect(fixture.exclude == Self.opened)
        #expect(await fixture.project.workspaceFileSharing() == .committed)
        #expect(fixture.project.workspaceSettings().source == .repoFile)
    }

    @Test("Move to the project, Kept local: all of .drakkar/ stays out of git; back to this Mac it stays out")
    func moveKeptLocalAndBack() async throws {
        let fixture = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/setup.sh" }
        #expect(await fixture.project.saveWorkspaceFile(sharing: .keptLocal))
        #expect(fixture.exclude == Self.opened + "/.drakkar/\n")
        #expect(await fixture.project.workspaceFileSharing() == .keptLocal)

        #expect(await fixture.project.moveWorkspaceSettingsToThisMac())
        #expect(fixture.exclude == Self.opened + "/.drakkar/\n")
    }

    @Test("Back to this Mac after Committed: scripts not in git are kept out again; committed ones stay in git")
    func moveBack() async throws {
        let untracked = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/setup.sh" }
        #expect(await untracked.project.saveWorkspaceFile(sharing: .committed))
        #expect(untracked.exclude == Self.opened)
        #expect(await untracked.project.moveWorkspaceSettingsToThisMac())
        #expect(untracked.exclude == Self.opened + "/.drakkar/\n")
        #expect(untracked.project.workspaceSettings().source == .drakkar)

        let committed = [
            ".drakkar/setup.sh": "setup\n", WorkspaceConfig.relativePath: #"{"setup": ".drakkar/setup.sh"}"#,
        ]
        let tracked = await open(try await repository(committed: committed))
        let folder = await tracked.project.drakkarFolder()
        #expect(folder.isTracked == true && folder.isConfigTracked)
        #expect(await tracked.project.moveWorkspaceSettingsToThisMac())
        #expect(tracked.exclude == Self.opened)
        #expect(FileManager.default.fileExists(atPath: tracked.root.appending(path: ".drakkar/setup.sh").path))
    }

    @Test("Kept local is refused while git tracks files in .drakkar/; Committed still removes a line left from before")
    func trackedNotKeptLocal() async throws {
        let committed = [
            ".drakkar/setup.sh": "setup\n", WorkspaceConfig.relativePath: #"{"setup": ".drakkar/setup.sh"}"#,
        ]
        let fixture = await open(try await repository(committed: committed))
        #expect(!(await fixture.project.setWorkspaceFileSharing(.keptLocal)))
        #expect(fixture.exclude == Self.opened)
        #expect(fixture.project.notice != nil)

        try write(".git/info/exclude", Self.opened + "/.drakkar/\n", in: fixture.root)
        #expect(await fixture.project.workspaceFileSharing() == .keptLocal)
        #expect(await fixture.project.setWorkspaceFileSharing(.committed))
        #expect(fixture.exclude == Self.opened)
    }

    // MARK: - The agent's tool

    @Test("On this Mac the tool drops .drakkar/ from copy and says Drakkar keeps it out of git and copies it")
    func toolThisMac() async throws {
        let fixture = await open(try await repository(Self.scripts))
        let result = await save(["copy": [".env*", ".drakkar/"]], in: fixture)
        #expect(!result.isError, "\(result.text)")
        let json = try decode(result)
        #expect(json["dropped"]?.arrayValue?.compactMap(\.stringValue) == [".drakkar/"])
        #expect(
            json["note"]?.stringValue
                == "Saved on this Mac. The copy list applies now; setup and teardown wait for the user's Allow. "
                + ".drakkar/ is kept out of git and copied into workspaces and agent copies by Drakkar."
        )
        #expect(fixture.app.preferences(for: fixture.root).copyPaths == [".env*"])
        #expect(fixture.exclude == Self.opened + "/.drakkar/\n")
    }

    @Test("In the project's file the note names the scripts going to git (Committed), or says Kept local or in git")
    func toolProjectNotes() async throws {
        var files = Self.scripts
        files[WorkspaceConfig.relativePath] = #"{"setup": ".drakkar/setup.sh"}"#
        let fixture = await open(try await repository(files))
        let committed = try decode(await save(["copy": [".env", ".drakkar"]], in: fixture))
        #expect(committed["dropped"]?.arrayValue?.compactMap(\.stringValue) == [".drakkar"])
        #expect(
            committed["note"]?.stringValue
                == "Saved to .drakkar/workspace.json. The copy list applies now; setup and teardown wait for the user's "
                + "Allow. The commands use the scripts in .drakkar/ (lib.sh, serve.sh, setup.sh, teardown.sh); they go "
                + "to git with workspace.json (Committed). Do not commit them unless the user asks."
        )

        #expect(await fixture.project.setWorkspaceFileSharing(.keptLocal))
        let kept = try decode(await save(["copy": [".env", "vendor/"]], in: fixture))
        #expect(
            kept["note"]?.stringValue?.hasSuffix(
                ".drakkar/ is kept out of git (Kept local); Drakkar copies it into workspaces and agent copies."
            ) == true
        )

        let committedFiles = [".drakkar/setup.sh": "setup\n", WorkspaceConfig.relativePath: #"{"setup": "make"}"#]
        let tracked = await open(try await repository(committed: committedFiles))
        let note = try decode(await save(["copy": [".drakkar/"]], in: tracked))
        #expect(
            note["note"]?.stringValue?.hasSuffix(
                ".drakkar/ is in git: new or changed scripts there are changes to commit with the code."
            ) == true
        )
        #expect(note["dropped"]?.arrayValue?.compactMap(\.stringValue) == [".drakkar/"])
    }

    // MARK: - Helpers

    private func save(_ arguments: [String: LSPAny], in fixture: Fixture) async -> MCPToolResult {
        let pane = fixture.project.newTab(.claude).orderedPanes[0]
        return await DrakkarTools(app: fixture.app).call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: arguments,
            agentID: pane.agentID
        )
    }

    private func decode(_ result: MCPToolResult) throws -> LSPAny {
        try JSONDecoder().decode(LSPAny.self, from: Data(result.text.utf8))
    }

    private func write(_ path: String, _ text: String, in root: URL) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func git(_ arguments: [String], in folder: URL) async throws {
        let runner = SystemProcessRunner(environment: DiskWorkspaces.environment)
        let result = try await runner.run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder)
        )
        #expect(result.succeeded, "\(result.stderrText)")
    }
}
