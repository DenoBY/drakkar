import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// `.drakkar/workspace/` beside the workspace settings: kept out of git on this Mac, the choice on the way to the
/// project, the way back, and what the agent's tool says about it.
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
        ".drakkar/workspace/setup.sh": "setup\n", ".drakkar/workspace/teardown.sh": "down\n",
        ".drakkar/workspace/serve.sh": "serve\n",
        ".drakkar/workspace/lib.sh": "lib\n",
    ]

    // MARK: - This Mac

    @Test(
        "Opening a project like primrose keeps .drakkar/workspace/ out of git; the user's lines and a hand-added .drakkar/workspace/ row go"
    )
    func primrose() async throws {
        let root = try await repository(Self.scripts)
        let fixture = await open(root) { entry in
            entry.setupCommand = ".drakkar/workspace/setup.sh"
            entry.teardownCommand = ".drakkar/workspace/teardown.sh"
            entry.copyPaths = [".env*", ".drakkar/workspace/", "vendor/"]
        }
        #expect(await eventually { fixture.exclude == Self.opened + "/.drakkar/workspace/\n" }, "\(fixture.exclude)")
        #expect(fixture.project.settings.snapshot().copy == [".env*", "vendor/"])
        let folder = await fixture.project.settings.drakkarFolder()
        #expect(folder.scripts == ["lib.sh", "serve.sh", "setup.sh", "teardown.sh"] && folder.isUntracked)
    }

    @Test(
        "Nothing is added when git tracks a file in .drakkar/workspace/, when there is no folder, or in the project's file"
    )
    func notExcluded() async throws {
        let tracked = await open(
            try await repository(
                [".drakkar/workspace/new.sh": "new\n"],
                committed: [".drakkar/workspace/old.sh": "old\n"]
            )
        )
        await tracked.project.settings.keepDrakkarFolderOutOfGit()
        #expect(tracked.exclude == Self.opened)

        let missing = await open(try await repository())
        await missing.project.settings.keepDrakkarFolderOutOfGit()
        #expect(missing.exclude == Self.opened)

        var files = Self.scripts
        files[WorkspaceConfig.relativePath] = #"{"setup": ".drakkar/workspace/setup.sh"}"#
        let inProject = await open(try await repository(files))
        await inProject.project.settings.keepDrakkarFolderOutOfGit()
        #expect(inProject.exclude == Self.opened)
    }

    @Test(
        "Once git tracks a file in .drakkar/workspace/, the exact line Drakkar wrote goes; the user's own .drakkar line stays"
    )
    func trackedDropsDrakkarLine() async throws {
        let fixture = await open(
            try await repository(
                [".drakkar/workspace/new.sh": "new\n"],
                committed: [".drakkar/workspace/old.sh": "old\n"]
            )
        )
        try write(".git/info/exclude", Self.opened + "/.drakkar/workspace/\n.drakkar\n", in: fixture.root)
        await fixture.project.settings.keepDrakkarFolderOutOfGit()
        #expect(fixture.exclude == Self.opened + ".drakkar\n")
    }

    // MARK: - This Mac → Project → This Mac

    @Test("Move settings to the project? starts on Committed, or on Kept local after a Kept local round trip")
    func movingStartsWhereItWas() async throws {
        let fixture = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/workspace/setup.sh" }
        #expect(await eventually { fixture.exclude.contains("/.drakkar/workspace/") })
        #expect(await fixture.project.settings.movingFolderSharing() == .committed)

        #expect(await fixture.project.settings.saveWorkspaceFile(sharing: .keptLocal))
        #expect(await fixture.project.settings.moveWorkspaceSettingsToThisMac())
        #expect(await fixture.project.settings.movingFolderSharing() == .keptLocal)
        #expect(
            await fixture.project.settings.saveWorkspaceFile(
                sharing: await fixture.project.settings.movingFolderSharing()
            )
        )
        #expect(fixture.exclude == Self.opened + "/.drakkar/workspace/\n")

        #expect(await fixture.project.settings.setWorkspaceFileSharing(.committed))
        #expect(await fixture.project.settings.movingFolderSharing() == .committed)
    }

    @Test("A .drakkar line of the user's own makes the move start on Kept local")
    func ownLineStartsKeptLocal() async throws {
        let fixture = await open(try await repository(Self.scripts))
        try write(".git/info/exclude", Self.opened + ".drakkar/workspace/\n", in: fixture.root)
        #expect(await fixture.project.settings.movingFolderSharing() == .keptLocal)
    }

    @Test("Move to the project, Committed: the line Drakkar added goes, so workspace.json and the scripts show")
    func moveCommitted() async throws {
        let fixture = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/workspace/setup.sh" }
        #expect(await eventually { fixture.exclude.contains("/.drakkar/workspace/") })
        #expect(await fixture.project.settings.saveWorkspaceFile(sharing: .committed))
        #expect(fixture.exclude == Self.opened)
        #expect(await fixture.project.settings.workspaceFileSharing() == .committed)
        #expect(fixture.project.settings.snapshot().source == .repoFile)
    }

    @Test("Move to the project, Kept local: all of .drakkar/workspace/ stays out of git; back to this Mac it stays out")
    func moveKeptLocalAndBack() async throws {
        let fixture = await open(try await repository(Self.scripts)) { $0.setupCommand = ".drakkar/workspace/setup.sh" }
        #expect(await fixture.project.settings.saveWorkspaceFile(sharing: .keptLocal))
        #expect(fixture.exclude == Self.opened + "/.drakkar/workspace/\n")
        #expect(await fixture.project.settings.workspaceFileSharing() == .keptLocal)

        #expect(await fixture.project.settings.moveWorkspaceSettingsToThisMac())
        #expect(fixture.exclude == Self.opened + "/.drakkar/workspace/\n")
    }

    @Test("This Mac → Project asks first with scripts git does not track, naming them; without, it moves at once")
    func moveToProjectAsks() async throws {
        let scripts = await open(try await repository(Self.scripts)) { $0.setupCommand = "make" }
        let asking = WorkspaceSettingsMachines(project: scripts.project, machines: [])
        asking.startCounting()
        defer { asking.stopCounting() }
        await asking.firstRead()
        let question = await asking.moveToProject()
        #expect(question?.scripts == ["lib.sh", "serve.sh", "setup.sh", "teardown.sh"])
        #expect(question?.sharing == .committed)
        #expect(scripts.project.settings.snapshot().source == .drakkar)

        let plain = await open(try await repository()) { $0.setupCommand = "make" }
        let moving = WorkspaceSettingsMachines(project: plain.project, machines: [])
        moving.startCounting()
        defer { moving.stopCounting() }
        await moving.firstRead()
        #expect(await moving.moveToProject() == nil)
        #expect(await eventually { plain.project.settings.snapshot().source == .repoFile })
    }

    @Test("This Mac → Project of a card closed while .drakkar/workspace/ was read neither asks nor moves")
    func moveToProjectAfterClose() async throws {
        let fixture = await open(try await repository()) { $0.setupCommand = "make" }
        let machines = WorkspaceSettingsMachines(project: fixture.project, machines: [])
        machines.startCounting()
        await machines.firstRead()
        machines.form.setup = "npm ci"
        let moving = Task { await machines.moveToProject() }
        machines.stopCounting()
        #expect(await moving.value == nil)
        // The move saves the fields before it writes the file.
        #expect(fixture.project.settings.snapshot().setup == "make")
        #expect(fixture.project.settings.snapshot().source == .drakkar)
    }

    @Test("Back to this Mac after Committed: scripts not in git are kept out again; committed ones stay in git")
    func moveBack() async throws {
        let untracked = await open(try await repository(Self.scripts)) {
            $0.setupCommand = ".drakkar/workspace/setup.sh"
        }
        #expect(await untracked.project.settings.saveWorkspaceFile(sharing: .committed))
        #expect(untracked.exclude == Self.opened)
        #expect(await untracked.project.settings.moveWorkspaceSettingsToThisMac())
        #expect(untracked.exclude == Self.opened + "/.drakkar/workspace/\n")
        #expect(untracked.project.settings.snapshot().source == .drakkar)

        let committed = [
            ".drakkar/workspace/setup.sh": "setup\n",
            WorkspaceConfig.relativePath: #"{"setup": ".drakkar/workspace/setup.sh"}"#,
        ]
        let tracked = await open(try await repository(committed: committed))
        let folder = await tracked.project.settings.drakkarFolder()
        #expect(folder.isTracked == true && folder.isConfigTracked)
        #expect(await tracked.project.settings.moveWorkspaceSettingsToThisMac())
        #expect(tracked.exclude == Self.opened)
        #expect(
            FileManager.default.fileExists(atPath: tracked.root.appending(path: ".drakkar/workspace/setup.sh").path)
        )
    }

    @Test(
        "Kept local is refused while git tracks files in .drakkar/workspace/; Committed still removes a line left from before"
    )
    func trackedNotKeptLocal() async throws {
        let committed = [
            ".drakkar/workspace/setup.sh": "setup\n",
            WorkspaceConfig.relativePath: #"{"setup": ".drakkar/workspace/setup.sh"}"#,
        ]
        let fixture = await open(try await repository(committed: committed))
        #expect(!(await fixture.project.settings.setWorkspaceFileSharing(.keptLocal)))
        #expect(fixture.exclude == Self.opened)
        #expect(fixture.project.notice != nil)

        try write(".git/info/exclude", Self.opened + "/.drakkar/workspace/\n", in: fixture.root)
        #expect(await fixture.project.settings.workspaceFileSharing() == .keptLocal)
        #expect(await fixture.project.settings.setWorkspaceFileSharing(.committed))
        #expect(fixture.exclude == Self.opened)
    }

    // MARK: - The agent's tool

    @Test("On this Mac the tool drops .drakkar/workspace/ from copy and says Drakkar keeps it out of git and copies it")
    func toolThisMac() async throws {
        let fixture = await open(try await repository(Self.scripts))
        let result = await save(["copy": [".env*", ".drakkar/workspace/"]], in: fixture)
        #expect(!result.isError, "\(result.text)")
        let json = try decode(result)
        #expect(json["dropped"]?.arrayValue?.compactMap(\.stringValue) == [".drakkar/workspace/"])
        #expect(
            json["note"]?.stringValue
                == "Saved on this Mac. The copy list applies now; the commands wait for the user's Allow. "
                + ".drakkar/workspace/ is kept out of git and copied into workspaces and agent copies by Drakkar."
        )
        #expect(fixture.app.preferences.preferences(for: fixture.root).copyPaths == [".env*"])
        #expect(fixture.exclude == Self.opened + "/.drakkar/workspace/\n")
    }

    @Test("In the project's file the note names the scripts going to git (Committed), or says Kept local or in git")
    func toolProjectNotes() async throws {
        var files = Self.scripts
        files[WorkspaceConfig.relativePath] = #"{"setup": ".drakkar/workspace/setup.sh"}"#
        let fixture = await open(try await repository(files))
        let committed = try decode(await save(["copy": [".env", ".drakkar"]], in: fixture))
        #expect(committed["dropped"]?.arrayValue?.compactMap(\.stringValue) == [".drakkar"])
        #expect(
            committed["note"]?.stringValue
                == "Saved to .drakkar/workspace/workspace.json. The copy list applies now; the commands wait for the user's "
                + "Allow. The commands use the scripts in .drakkar/workspace/ (lib.sh, serve.sh, setup.sh, teardown.sh); they go "
                + "to git with workspace.json (Committed). Do not commit them unless the user asks."
        )

        #expect(await fixture.project.settings.setWorkspaceFileSharing(.keptLocal))
        let kept = try decode(await save(["copy": [".env", "vendor/"]], in: fixture))
        #expect(
            kept["note"]?.stringValue?.hasSuffix(
                ".drakkar/workspace/ is kept out of git (Kept local); Drakkar copies it into workspaces and agent copies."
            ) == true
        )

        let committedFiles = [
            ".drakkar/workspace/setup.sh": "setup\n", WorkspaceConfig.relativePath: #"{"setup": "make"}"#,
        ]
        let tracked = await open(try await repository(committed: committedFiles))
        let note = try decode(await save(["copy": [".drakkar/workspace/"]], in: tracked))
        #expect(
            note["note"]?.stringValue?.hasSuffix(
                ".drakkar/workspace/ is in git: new or changed scripts there are changes to commit with the code."
            ) == true
        )
        #expect(note["dropped"]?.arrayValue?.compactMap(\.stringValue) == [".drakkar/workspace/"])
    }

    // MARK: - A workspace of several repositories

    /// `ivroshe` without git holding `api`, `web` and a `.drakkar/` with more than `workspace/`, opened, with a
    /// workspace of both.
    private func groupRoot() async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let folder = disk.repo("ivroshe")
        try disk.write(".drakkar/workspace/setup.sh", "setup\n", in: folder)
        try disk.write(".drakkar/own.md", "own\n", in: folder)
        let root = await disk.open(folder)
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(root.creations.error == nil)
        for member in root.members { await member.refreshGit() }
        return (disk, root)
    }

    @Test("Delete of a workspace of several repositories takes its .drakkar/workspace/ and folder; Undo brings them")
    func groupDelete() async throws {
        let (disk, root) = try await groupRoot()
        let group = try #require(disk.app.workspaceGroups.all.first)
        let holder = group.folder.appending(path: ".drakkar").path(percentEncoded: false)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: holder)) == nil)
        #expect(disk.exists(group.folder.appending(path: ".drakkar/workspace/setup.sh")))
        #expect(!disk.exists(group.folder.appending(path: ".drakkar/own.md")))

        let review = disk.center.store(for: root)
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        #expect(facts.keptFiles.isEmpty)
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(!disk.exists(group.folder))
        #expect(disk.exists(disk.repo("ivroshe").appending(path: ".drakkar/workspace/setup.sh")))
        #expect(disk.exists(disk.repo("ivroshe").appending(path: ".drakkar/own.md")))

        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a Delete notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await review.finish.undoDelete(undo)
        #expect(disk.exists(group.folder.appending(path: ".drakkar/workspace/setup.sh")))
    }

    @Test("A file of someone's in the .drakkar of a workspace of several repositories stays with its folder")
    func groupDeleteLeavesOtherFiles() async throws {
        let (disk, root) = try await groupRoot()
        let group = try #require(disk.app.workspaceGroups.all.first)
        try disk.write(".drakkar/notes.md", "notes\n", in: group.folder)

        let review = disk.center.store(for: root)
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        let facts = try #require(try await review.groupFinish.groupDeleteFacts(of: model))
        await review.groupFinish.runGroupDelete(facts, choice: facts.defaultChoice)
        #expect(disk.exists(group.folder.appending(path: ".drakkar/notes.md")))
        #expect(!disk.exists(group.folder.appending(path: ".drakkar/workspace")))
    }

    // MARK: - Helpers

    private func save(_ arguments: [String: JSONValue], in fixture: Fixture) async -> MCPToolResult {
        let pane = fixture.project.tabState.newTab(.claude).orderedPanes[0]
        return await DrakkarTools(app: fixture.app).call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: arguments,
            agentID: pane.agentID
        )
    }

    private func decode(_ result: MCPToolResult) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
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
