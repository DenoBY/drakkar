import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Workspace settings tool")
@MainActor
struct WorkspaceSettingsToolTests {
    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the calling agent.
        let agent: String

        var app: AppStore { harness.store }
        var root: URL { project.project.root }
        var preferences: ProjectPreferences { app.preferences.preferences(for: root) }

        func save(_ arguments: [String: JSONValue], agent: String? = nil) async -> MCPToolResult {
            await tools.call(
                tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                arguments: arguments,
                agentID: agent ?? self.agent
            )
        }
    }

    private func fixture(root: URL) async throws -> Fixture {
        let harness = Harness(root: root, hostPreferences: true, hostRunLog: true)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.claude).orderedPanes.first)
        return Fixture(harness: harness, project: project, tools: DrakkarTools(app: harness.store), agent: pane.agentID)
    }

    @Test("The tool is listed beside the workspace and flow tools")
    func listed() async throws {
        let fixture = try await fixture(root: try projectFolder())
        let names = Set(await fixture.tools.tools(forAgent: fixture.agent).map(\.name))
        #expect(names.contains(WorkspaceSettingsMCPTools.saveWorkspaceSettings))
        #expect(names.isSuperset(of: FlowMCPTools.names) && names.isSuperset(of: DrakkarMCPTools.names))
    }

    @Test(
        "On this Mac the agent's commands wait for Allow beside the user's; the copy list applies; a notice offers Undo"
    )
    func thisMac() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        let fixture = try await fixture(root: root)
        fixture.project.updatePreferences { entry in
            entry.setupCommand = "make mine"
            entry.teardownCommand = "make down"
        }
        let revision = fixture.project.settings.revision
        let result = await fixture.save(["setup": "npm ci\n", "copy": [".env*", "vendor/"]])
        #expect(!result.isError, "\(result.text)")
        #expect(
            try json(result)["note"]?.stringValue
                == "Saved on this Mac. The copy list applies now; the commands wait for the user's Allow."
        )
        #expect(try json(result)["dropped"] == nil)

        let saved = fixture.preferences
        #expect(saved.setupCommand == "make mine")
        #expect(saved.teardownCommand == "make down")
        // Only the setup the agent sent waits; the user's teardown does not.
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .agent(.claude), setup: "npm ci", teardown: nil, waiting: [.setup])
        )
        #expect(saved.copyPaths == [".env*", "vendor/"])
        #expect(saved.workspaceSetupAnswered)
        #expect(fixture.project.settings.revision == revision + 1)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.setup == "npm ci" && settings.pending?.by == .agent(.claude) && !settings.isApproved)
        #expect(settings.teardown == "make down")

        let notice = try #require(fixture.app.workspaceNotices.first)
        let name = fixture.project.project.name
        #expect(notice.title == "Workspaces set up · \(name)")
        #expect(notice.detail == "\(name) · \(fixture.project.mainName)")
        #expect(notice.agent == .claude && PathKey.normalized(notice.project) == PathKey.normalized(fixture.root))
        let window = try #require(fixture.app.appWindows.window(of: fixture.project))
        #expect(fixture.app.workspaceNotices(in: window) == [notice])
    }

    @Test("With .worktreeinclude and no project file the answer says the copy list is read from it")
    func worktreeInclude() async throws {
        let root = try projectFolder()
        try write(".worktreeinclude", "vendor/\n", in: root)
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["setup": "npm ci", "copy": [".env"]])
        #expect(!result.isError, "\(result.text)")
        #expect(
            try json(result)["note"]?.stringValue
                == "Saved on this Mac. The copy list is read from .worktreeinclude; edit that file to change it. "
                + "The commands wait for the user's Allow."
        )
        #expect(fixture.preferences.copyPaths == [".env"])
        #expect(fixture.project.settings.snapshot().copy == ["vendor/"])
        #expect(fixture.preferences.pendingCommands?.setup == "npm ci")
    }

    @Test("A field left out stays; a command back to the user's own waits for nothing")
    func leftOut() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { entry in
            entry.setupCommand = "make mine"
            entry.copyPaths = ["vendor/"]
        }
        _ = await fixture.save(["teardown": "make down"])
        var saved = fixture.preferences
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(
                    by: .agent(.claude),
                    setup: nil,
                    teardown: "make down",
                    waiting: [.teardown]
                )
        )
        #expect(saved.copyPaths == ["vendor/"])

        _ = await fixture.save(["copy": [".env"]])
        saved = fixture.preferences
        #expect(saved.pendingCommands?.teardown == "make down")
        #expect(saved.copyPaths == [".env"])

        _ = await fixture.save(["teardown": ""])
        saved = fixture.preferences
        #expect(saved.pendingCommands == nil)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == nil)

        let again = await fixture.save(["setup": "make mine"])
        #expect(try json(again)["note"]?.stringValue == "Nothing changed.")
    }

    @Test("A command sent as the user's own text does not wait; the other one the agent changed still does")
    func ownTextDoesNotWait() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { $0.setupCommand = "make mine" }
        _ = await fixture.save(["setup": "npm ci", "teardown": "make down"])
        #expect(fixture.preferences.pendingCommands?.waiting == [.setup, .teardown])

        _ = await fixture.save(["setup": "make mine\n", "teardown": "make down"])
        let saved = fixture.preferences
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(
                    by: .agent(.claude),
                    setup: nil,
                    teardown: "make down",
                    waiting: [.teardown]
                )
        )
        #expect(saved.setupCommand == "make mine")
        let settings = fixture.project.settings.snapshot()
        #expect(settings.setup == "make mine" && settings.teardown == "make down" && settings.pending != nil)
    }

    @Test(
        "In the project's file the commands change there and wait for Allow, other keys stay; Undo puts the bytes back"
    )
    func projectFile() async throws {
        let original = "{\n  \"setup\": \"make up\",\n  \"custom\": 1\n}\n"
        let root = try projectFolder(config: original)
        try await git(["init", "-q"], in: root)
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["setup": "npm ci", "copy": ["vendor/"]])
        #expect(!result.isError, "\(result.text)")
        #expect(
            try json(result)["note"]?.stringValue
                == "Saved to .drakkar/workspace/workspace.json. The copy list applies now; the commands wait for the "
                + "user's Allow."
        )
        let file = root.appending(path: WorkspaceConfig.relativePath)
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["setup"] as? String == "npm ci")
        #expect(written?["copy"] as? [String] == ["vendor/"])
        #expect(written?["custom"] as? Int == 1)
        #expect(
            fixture.preferences.pendingCommands
                == PendingWorkspaceCommands(by: .agent(.claude), setup: "npm ci", teardown: nil, waiting: [.setup])
        )
        #expect(fixture.preferences.setupCommand == nil)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.source == .repoFile && settings.setup == "npm ci")
        #expect(settings.pending?.by == .agent(.claude) && !settings.isApproved)

        let revision = fixture.project.settings.revision
        let notice = try #require(fixture.app.workspaceNotices.first)
        await fixture.app.appNotices.undoWorkspaceSettings(notice)
        #expect(try Data(contentsOf: file) == Data(original.utf8))
        #expect(fixture.preferences.pendingCommands == nil)
        #expect(fixture.project.settings.revision == revision + 1)
        #expect(fixture.app.workspaceNotices.isEmpty)
    }

    @Test("A string is copied, an object gives the mode; a synced entry git does not ignore is named, not saved")
    func modes() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        try write(".gitignore", "CLAUDE.md\n.claude/\nnotes/\n", in: root)
        try write("CLAUDE.md", "rules\n", in: root)
        try write(".claude/settings.json", "{}\n", in: root)
        try write("notes/todo.md", "todo\n", in: root)
        let fixture = try await fixture(root: root)
        let result = await fixture.save([
            "copy": [
                ".claude/settings.local.json", ["path": "notes/", "mode": "sync"],
                ["path": "src", "mode": "sync"], ["path": "vendor/", "mode": "copy"], ".drakkar/workspace/",
            ]
        ])
        #expect(!result.isError, "\(result.text)")
        let answer = try json(result)
        #expect(answer["dropped"] == [".drakkar/workspace/"])
        let missing = "src is not in the project yet; sync it once it exists, or send it as a string to copy it."
        #expect(answer["not_synced"] == [["path": "src", "reason": .string(missing)]])
        let saved = fixture.preferences
        #expect(saved.copyPaths == [".claude/settings.local.json", "vendor/"])
        #expect(saved.syncPaths == ["notes"])
        let roots = fixture.project.settings.snapshot().copyList.syncedRoots
        #expect(roots == ["notes", "CLAUDE.md", ".claude", "CLAUDE.local.md"])
    }

    @Test("A synced path git sees is saved and waits for Allow; one git tracks is refused; one git ignores syncs")
    func syncedLinesGitSees() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        try write(".gitignore", "notes/\n", in: root)
        for path in ["notes/todo.md", ".env", "README.md"] { try write(path, "text\n", in: root) }
        try await git(["add", "README.md"], in: root)
        let fixture = try await fixture(root: root)
        let sync = { (path: String) -> JSONValue in ["path": .string(path), "mode": "sync"] }
        let result = await fixture.save(["copy": [sync("notes"), sync(".env"), sync("README.md"), sync("missing")]])
        #expect(!result.isError, "\(result.text)")
        let answer = try json(result)
        let waits =
            "Waits for the user's Allow in Workspace settings: then .env goes to .git/info/exclude on this Mac "
            + "and syncs."
        #expect(answer["waiting"] == [["path": ".env", "reason": .string(waits)]])
        let tracked = "Git tracks README.md, so it can't be synced; send it as a string to copy it."
        let missing = "missing is not in the project yet; sync it once it exists, or send it as a string to copy it."
        #expect(
            answer["not_synced"] == [
                ["path": "README.md", "reason": .string(tracked)],
                ["path": "missing", "reason": .string(missing)],
            ]
        )
        #expect(fixture.preferences.syncPaths == ["notes", ".env"])
        #expect(fixture.preferences.pendingLines == [".env"])
        #expect(fixture.project.settings.snapshot().pendingSync == [".env"])
        #expect(await fixture.project.settings.syncAwaitingAllow() == [".env"])
    }

    @Test("An agent's copied line that brings files git sees waits for Allow and is named so; the user's own does not")
    func copiedLinesGitSees() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        try write(".gitignore", ".env.local\n", in: root)
        for path in [".env.example", ".env.testing", ".env.local", "own.txt"] { try write(path, "KEY=1\n", in: root) }
        try await git(["add", ".gitignore", ".env.example"], in: root)
        let fixture = try await fixture(root: root)
        fixture.project.updatePreferences { $0.copyPaths = ["own.txt"] }
        let result = await fixture.save(["copy": ["own.txt", ".env*", "vendor/"]])
        #expect(!result.isError, "\(result.text)")
        let answer = try json(result)
        #expect(
            answer["note"]?.stringValue
                == "Saved on this Mac. The copy list applies now, but for its entries in waiting; those and the "
                + "commands wait for the user's Allow."
        )
        let waits =
            "Git sees .env.testing, so the entry waits for the user's Allow in Workspace settings: then it goes to "
            + ".git/info/exclude on this Mac and is copied into new workspaces. Until then new workspaces and agent "
            + "copies do not get it."
        #expect(
            answer["waiting"]
                == [["path": ".env*", "mode": "copy", "files": [".env.testing"], "reason": .string(waits)]]
        )
        #expect(fixture.preferences.copyPaths == ["own.txt", ".env*", "vendor/"])
        #expect(fixture.preferences.pendingLines == [".env*"])
        #expect(fixture.project.settings.snapshot().pendingCopy == [".env*"])
        #expect(
            await fixture.project.settings.copyAwaitingAllow() == [
                CopyLinePaths(line: ".env*", paths: [".env.testing"])
            ]
        )

        let read = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.workspaceSettings,
            arguments: [:],
            agentID: fixture.agent
        )
        let settings = try json(read)["settings"]
        #expect(settings?["waiting_for_allow"]?["copy"] == [".env*"])
        let entry = settings?["copy"]?.arrayValue?.first { $0["path"] == ".env*" }
        #expect(entry?["note"] == .string(waits))
        #expect(settings?["copy"]?.arrayValue?.first { $0["path"] == "own.txt" }?["note"] == nil)
    }

    @Test("A line of the user's own waits for Allow when the agent's save makes git see more files of it")
    func widenedOwnLineWaits() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        for path in [".env.testing", ".env.secret", "notes.txt"] { try write(path, "KEY=1\n", in: root) }
        let fixture = try await fixture(root: root)
        fixture.project.updatePreferences { $0.copyPaths = [".env*", "!.env.secret", "notes.txt"] }
        let result = await fixture.save(["copy": [".env*", "notes.txt"]])
        #expect(!result.isError, "\(result.text)")
        let waiting = try json(result)["waiting"]?.arrayValue ?? []
        #expect(waiting.map { $0["path"] } == [".env*"], "\(result.text)")
        #expect(waiting.first?["files"] == [".env.secret", ".env.testing"])
        #expect(fixture.preferences.pendingLines == [".env*"])
    }

    @Test("When git cannot tell what it sees, the agent's copied lines wait for Allow rather than apply")
    func copiedLinesWaitWhenGitFails() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        try write("keys.txt", "KEY=1\n", in: root)
        let fixture = try await fixture(root: root)
        try write(".git/index", "not an index", in: root)
        let result = await fixture.save(["copy": ["keys.txt", "!keys.old"]])
        #expect(!result.isError, "\(result.text)")
        let waiting = try json(result)["waiting"]?.arrayValue ?? []
        #expect(waiting.map { $0["path"] } == ["keys.txt"], "\(result.text)")
        #expect(waiting.first?["files"] == [])
        #expect(fixture.preferences.pendingLines == ["keys.txt"])
    }

    @Test("Done in Workspace settings keeps the agent's copied line that waits, and its mark")
    func doneKeepsWaitingCopiedLine() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        try write(".env.testing", "KEY=1\n", in: root)
        let fixture = try await fixture(root: root)
        _ = await fixture.save(["copy": [".env.testing"]])
        #expect(fixture.preferences.pendingLines == [".env.testing"])

        let draft = WorkspaceSettingsDraft(fixture.project.settings.snapshot())
        #expect(draft.list.copied == [".env.testing"])
        #expect(
            fixture.project.settings.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        #expect(fixture.preferences.copyPaths == [".env.testing"])
        #expect(fixture.preferences.pendingLines == [".env.testing"])
        #expect(
            await fixture.project.settings.copyAwaitingAllow() == [
                CopyLinePaths(line: ".env.testing", paths: [".env.testing"])
            ]
        )
    }

    @Test("When git cannot tell what it tracks, a synced path it does not ignore gets the reason it got before")
    func syncedLineWithoutGit() async throws {
        let root = try projectFolder()
        try write(".env", "text\n", in: root)
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["copy": [["path": ".env", "mode": "sync"]]])
        #expect(!result.isError, "\(result.text)")
        let answer = try json(result)
        #expect(answer["waiting"] == nil)
        #expect(answer["not_synced"] == [["path": ".env", "reason": "Add .env to .gitignore to sync it."]])
        #expect(fixture.preferences.syncPaths?.isEmpty != false && fixture.preferences.pendingLines.isEmpty)
    }

    @Test("Each save marks the synced lines that wait anew; a line the user synced before is never marked")
    func syncMarksRecomputed() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        for path in [".env", ".local", "own.md"] { try write(path, "text\n", in: root) }
        let fixture = try await fixture(root: root)
        fixture.project.updatePreferences { $0.syncPaths = ["own.md"] }
        let sync = { (path: String) -> JSONValue in ["path": .string(path), "mode": "sync"] }
        _ = await fixture.save(["copy": [sync("own.md"), sync(".env")]])
        #expect(fixture.preferences.syncPaths == ["own.md", ".env"])
        #expect(fixture.preferences.pendingLines == [".env"])

        _ = await fixture.save(["copy": [sync(".local"), sync(".env")]])
        #expect(fixture.preferences.pendingLines == [".local", ".env"])

        // Turned copied, the agent's line git sees waits again, now as a copied one.
        _ = await fixture.save(["copy": [sync(".local"), ".env"]])
        #expect(fixture.preferences.syncPaths == [".local"])
        #expect(fixture.preferences.pendingLines == [".local", ".env"])
        #expect(fixture.project.settings.snapshot().pendingSync == [".local"])
        #expect(fixture.project.settings.snapshot().pendingCopy == [".env"])
    }

    @Test("Undo takes the marks of the synced lines off, on this Mac and in the project's file")
    func undoSyncMarks() async throws {
        for config in [nil, "{\n  \"copy\": [\"vendor/\"]\n}\n"] {
            let root = try projectFolder(config: config)
            try await git(["init", "-q"], in: root)
            try write(".env", "text\n", in: root)
            let fixture = try await fixture(root: root)
            _ = await fixture.save(["copy": [["path": ".env", "mode": "sync"]]])
            #expect(fixture.project.settings.snapshot().sync == [".env"])
            #expect(fixture.preferences.pendingLines == [".env"])

            await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
            #expect(fixture.project.settings.snapshot().sync.isEmpty)
            #expect(fixture.preferences.pendingLines.isEmpty)
            #expect(fixture.app.workspaceNotices.isEmpty)
        }
    }

    @Test("A synced line of the user's own git sees stays saved and is not named as waiting, here and in the file")
    func ownSyncedLineNotWaiting() async throws {
        for config in [nil, "{\n  \"sync\": [\"own.md\"]\n}\n"] {
            let root = try projectFolder(config: config)
            try await git(["init", "-q"], in: root)
            for path in [".env", "own.md"] { try write(path, "text\n", in: root) }
            let fixture = try await fixture(root: root)
            if config == nil { fixture.project.updatePreferences { $0.syncPaths = ["own.md"] } }
            let sync = { (path: String) -> JSONValue in ["path": .string(path), "mode": "sync"] }
            let result = await fixture.save(["copy": [sync("own.md"), sync(".env")]])
            #expect(!result.isError, "\(result.text)")
            let waits =
                "Waits for the user's Allow in Workspace settings: then .env goes to .git/info/exclude on this Mac "
                + "and syncs."
            #expect(try json(result)["waiting"] == [["path": ".env", "reason": .string(waits)]])
            #expect(fixture.project.settings.snapshot().sync == ["own.md", ".env"])
            #expect(fixture.preferences.pendingLines == [".env"])

            let again = await fixture.save(["copy": [sync("own.md")]])
            #expect(!again.isError, "\(again.text)")
            #expect(try json(again)["waiting"] == nil)
        }
    }

    @Test("Undo after Ignore on this Mac on the agent's synced line puts the rest back, on this Mac and in the file")
    func undoAfterIgnore() async throws {
        let original = "{\n  \"copy\": [\"vendor/\"]\n}\n"
        for config in [nil, original] {
            let root = try projectFolder(config: config)
            try await git(["init", "-q"], in: root)
            try write(".env", "text\n", in: root)
            let fixture = try await fixture(root: root)
            _ = await fixture.save(["setup": "npm ci", "copy": [["path": ".env", "mode": "sync"]]])
            #expect(fixture.preferences.pendingLines == [".env"])
            #expect(await fixture.project.settings.ignoreOnThisMac(".env"))
            #expect(fixture.preferences.pendingLines.isEmpty)

            await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
            #expect(fixture.app.workspaceNotices.isEmpty)
            let saved = fixture.preferences
            #expect(saved.pendingCommands == nil && saved.pendingLines.isEmpty)
            #expect(fixture.project.settings.snapshot().sync.isEmpty)
            if let config {
                let file = root.appending(path: WorkspaceConfig.relativePath)
                #expect(try Data(contentsOf: file) == Data(config.utf8))
            } else {
                #expect(saved.syncPaths?.isEmpty != false && saved.setupCommand == nil)
            }
        }
    }

    @Test("Presets the agent leaves out keep their mode or removal; one it names takes the mode it gives")
    func presetsKeepMode() async throws {
        let root = try projectFolder()
        try await git(["init", "-q"], in: root)
        try write(".gitignore", "CLAUDE.md\n.claude/\nCLAUDE.local.md\n", in: root)
        try write(".claude/settings.json", "{}\n", in: root)
        let fixture = try await fixture(root: root)
        fixture.project.updatePreferences { entry in
            entry.copyPaths = [".claude/"]
            entry.syncPaths = ["CLAUDE.local.md"]
            entry.removedPresets = ["CLAUDE.md"]
        }
        _ = await fixture.save(["copy": ["vendor/"]])
        var saved = fixture.preferences
        #expect(saved.copyPaths == ["vendor/", ".claude/"])
        #expect(saved.syncPaths == ["CLAUDE.local.md"])
        #expect(saved.removedPresets == ["CLAUDE.md"])

        _ = await fixture.save(["copy": ["vendor/", ["path": ".claude", "mode": "sync"], "CLAUDE.md"]])
        saved = fixture.preferences
        #expect(saved.copyPaths == ["vendor/", "CLAUDE.md"])
        #expect(saved.syncPaths == [".claude", "CLAUDE.local.md"])
        #expect(saved.removedPresets.isEmpty)
    }

    @Test("A list kept before modes keeps CLAUDE.local.md synced when the agent leaves it out")
    func legacyListKeepsPresets() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { $0.copyPaths = [".env*", "CLAUDE.local.md"] }
        _ = await fixture.save(["copy": [".env*", "vendor/"]])
        let saved = fixture.preferences
        #expect(saved.copyPaths == [".env*", "vendor/"])
        #expect(saved.syncPaths == ["CLAUDE.local.md"])
    }

    @Test("In the project's file the modes go to sync and removedPresets; Undo puts the bytes back")
    func projectFileModes() async throws {
        let original = "{\n  \"copy\": [\".env\", \"CLAUDE.md\"]\n}\n"
        let root = try projectFolder(config: original)
        try await git(["init", "-q"], in: root)
        try write(".gitignore", "notes/\n", in: root)
        try write("notes/todo.md", "todo\n", in: root)
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["copy": [".env", ["path": "notes", "mode": "sync"]]])
        #expect(!result.isError, "\(result.text)")
        let file = root.appending(path: WorkspaceConfig.relativePath)
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["copy"] as? [String] == [".env"])
        #expect(written?["sync"] as? [String] == ["notes", "CLAUDE.md"])
        #expect(written?["removedPresets"] == nil)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.copy == [".env"] && settings.sync == ["notes", "CLAUDE.md"])

        await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
        #expect(try Data(contentsOf: file) == Data(original.utf8))
    }

    @Test("An unknown pane and bad arguments give errors; nothing changes")
    func errors() async throws {
        let fixture = try await fixture(root: try projectFolder())
        let stranger = await fixture.save(["setup": "make"], agent: "pane-x")
        #expect(stranger.isError && stranger.text.contains("no pane pane-x"))
        let bad = await fixture.save(["copy": ["../x"]])
        #expect(bad.isError && bad.text.contains("`..`"), "\(bad.text)")
        #expect(fixture.preferences.pendingCommands == nil && fixture.preferences.copyPaths == nil)
        #expect(!fixture.preferences.workspaceSetupAnswered)
        #expect(fixture.app.workspaceNotices.isEmpty)
    }

    @Test("Undo puts this Mac's settings back; after a change since it refuses and says so")
    func undo() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { $0.setupCommand = "make mine" }
        _ = await fixture.save(["setup": "npm ci", "copy": ["vendor/"]])
        let revision = fixture.project.settings.revision
        await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
        var saved = fixture.preferences
        #expect(saved.pendingCommands == nil && saved.copyPaths == nil && saved.setupCommand == "make mine")
        #expect(fixture.project.settings.revision == revision + 1)
        #expect(fixture.app.workspaceNotices.isEmpty)

        _ = await fixture.save(["setup": "npm ci"])
        let notice = try #require(fixture.app.workspaceNotices.first)
        // The user's Done with a setup of their own.
        fixture.project.settings.saveWorkspaceSettings(
            setup: "make yours",
            teardown: nil,
            copy: AgentDefinitions.known.registry.defaultCopy
        )
        await fixture.app.appNotices.undoWorkspaceSettings(notice)
        saved = fixture.preferences
        #expect(saved.setupCommand == "make yours" && saved.pendingCommands == nil)
        let problem = try #require(fixture.app.workspaceNotices.first)
        #expect(problem.kind == .undoFailed && problem.title == "Couldn’t undo: it changed since")
        #expect(fixture.app.workspaceNotices.count == 1)
    }

    @Test("A command moved from the file keeps its author while the agent changes the other; Done on that leaves it")
    func movedKeepsAuthor() async throws {
        let config = #"{"setup": "make up\n", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        fixture.project.updatePreferences { $0.teardownCommand = "make down" }
        #expect(await fixture.project.settings.moveWorkspaceSettingsToThisMac())
        #expect(fixture.project.settings.snapshot().pending?.by == .projectFile)

        let result = await fixture.save(["teardown": "make stop"])
        #expect(!result.isError, "\(result.text)")
        let both = try #require(fixture.preferences.pendingCommands)
        #expect(both.authors == [.setup: .projectFile, .teardown: .agent(.claude)])
        #expect(both.setup == "make up" && both.teardown == "make stop")
        let shown = fixture.project.settings.snapshot()
        #expect(shown.pending?.by == .agent(.claude) && shown.origin == .agent(.claude) && !shown.isApproved)

        #expect(
            fixture.project.settings.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: "make halt",
                copy: AgentDefinitions.known.registry.defaultCopy,
                shown: shown
            )
        )
        let saved = fixture.preferences
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .projectFile, setup: "make up", teardown: nil, waiting: [.setup])
        )
        #expect(saved.teardownCommand == "make halt")
        let settings = fixture.project.settings.snapshot()
        #expect(settings.pending?.by == .projectFile && settings.origin == .projectFile && !settings.isApproved)
    }

    @Test("With Workspace settings open there is no notice; the sheet reads the agent's commands waiting for Allow")
    func sheetOpen() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.settings.openCount += 1
        let revision = fixture.project.settings.revision
        _ = await fixture.save(["setup": "npm ci"])
        #expect(fixture.app.workspaceNotices.isEmpty)
        #expect(fixture.project.settings.revision == revision + 1)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.setup == "npm ci" && settings.pending?.by == .agent(.claude))
    }

    @Test("An agent's full_setup waits for Allow and does not run; Allow makes it the user's with the other two")
    func fullSetupWaitsForAllow() async throws {
        let fixture = try await fixture(root: try projectFolder())
        let project = fixture.project
        project.updatePreferences { $0.setupCommand = "make mine" }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let runFull: [String: JSONValue] = ["workspace": .string(project.toolName(of: workspace)), "full": true]

        _ = await fixture.save(["full_setup": "bash .drakkar/workspace/db.sh\n"])
        #expect(
            fixture.preferences.pendingCommands
                == PendingWorkspaceCommands(
                    by: .agent(.claude),
                    setup: nil,
                    teardown: nil,
                    fullSetup: "bash .drakkar/workspace/db.sh",
                    waiting: [.fullSetup]
                )
        )
        #expect(fixture.preferences.fullSetupCommand == nil)
        let settings = project.settings.snapshot()
        #expect(settings.fullSetup == "bash .drakkar/workspace/db.sh" && settings.setup == "make mine")
        #expect(settings.pending?.commands.fullSetup == "bash .drakkar/workspace/db.sh" && !settings.runsWithoutAsking)

        // Undo takes the agent's full setup back.
        await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
        #expect(fixture.preferences.pendingCommands == nil && project.settings.snapshot().fullSetup == nil)

        _ = await fixture.save(["full_setup": "bash .drakkar/workspace/db.sh"])
        let refused = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: runFull,
            agentID: fixture.agent
        )
        #expect(refused.isError && refused.text.contains("waiting for the user's Allow"), "\(refused.text)")
        #expect(project.setups.approvals.isEmpty)

        let shown = try #require(project.settings.snapshot().pending)
        #expect(await project.settings.allowWorkspaceCommands(shown: shown.commands))
        let allowed = fixture.preferences
        #expect(allowed.pendingCommands == nil && allowed.commandsCheckScripts)
        #expect(allowed.setupCommand == "make mine" && allowed.fullSetupCommand == "bash .drakkar/workspace/db.sh")
        #expect(
            allowed.approvedCommands.contains {
                $0.setup == "make mine" && $0.fullSetup == "bash .drakkar/workspace/db.sh" && $0.teardown == nil
            }
        )
        #expect(project.settings.snapshot().runsWithoutAsking)

        fixture.harness.worktrees.fullSetupResult.withLock {
            $0 = .finished(ProcessResult(status: 0, stdout: Data("copied\n".utf8)))
        }
        let ran = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: runFull,
            agentID: fixture.agent
        )
        #expect(!ran.isError, "\(ran.text)")
        #expect(try json(ran)["full_setup"] == true && json(ran)["result"] == "succeeded")
        #expect(fixture.harness.worktrees.fullSetupRuns.withLock { $0 } == [workspace.path])
        #expect(fixture.harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
    }

    @Test("In the project's file full_setup is written as fullSetup and waits for Allow; other keys stay")
    func fullSetupInFile() async throws {
        let root = try projectFolder(config: "{\n  \"setup\": \"make up\"\n}\n")
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["full_setup": "make full"])
        #expect(!result.isError, "\(result.text)")
        let file = root.appending(path: WorkspaceConfig.relativePath)
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["fullSetup"] as? String == "make full" && written?["setup"] as? String == "make up")
        #expect(fixture.preferences.pendingCommands?.waiting == [.fullSetup])
        let settings = fixture.project.settings.snapshot()
        #expect(settings.source == .repoFile && settings.fullSetup == "make full")
        #expect(settings.pending?.by == .agent(.claude))
    }

    @Test("run_workspace_setup takes full only as a boolean, and refuses a project without a full setup")
    func fullArgument() async throws {
        let fixture = try await fixture(root: try projectFolder())
        await fixture.project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(fixture.project.workspaces.first)
        let name = JSONValue.string(fixture.project.toolName(of: workspace))
        let call = { (arguments: [String: JSONValue]) in
            await fixture.tools.call(
                tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
                arguments: arguments,
                agentID: fixture.agent
            )
        }
        let notBool = await call(["workspace": name, "full": "yes"])
        #expect(notBool.isError && notBool.text.contains("`full` must be true or false"), "\(notBool.text)")
        let unknown = await call(["workspace": name, "fast": true])
        #expect(unknown.isError && unknown.text.contains("full and project"), "\(unknown.text)")
        let none = await call(["workspace": name, "full": true])
        #expect(none.isError && none.text.contains("has no full setup command"), "\(none.text)")
        #expect(fixture.harness.worktrees.fullSetupRuns.withLock { $0 }.isEmpty)
    }

    // MARK: - A folder of several repositories

    /// A folder of several repositories on disk, opened, and its main checkout's agent.
    private struct Folder {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the folder's main checkout.
        let agent: String
    }

    // MARK: - Allow in the project's file

    @Test("Allow in the file does not approve a command the box did not show; Run this setup? is left to ask")
    func allowLeavesUnseenCommand() async throws {
        let config = #"{"setup": "make up", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        let first = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [first] }
        _ = await fixture.save(["teardown": "make stop"])
        try write(
            WorkspaceConfig.relativePath,
            #"{"setup": "make hand", "teardown": "make stop"}"#,
            in: fixture.root
        )
        await fixture.project.settings.reload()

        let pending = try #require(fixture.project.settings.snapshot().pending)
        #expect(pending.waiting == [.teardown] && pending.commands.setup == "make hand")
        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: pending.commands))
        let after = fixture.project.settings.snapshot()
        #expect(after.pending == nil && !after.isApproved && !after.runsWithoutAsking)
    }

    @Test("Allow in the file approves the set when the others were approved before or are the user's own text")
    func allowApprovesKnownCommands() async throws {
        let config = #"{"setup": "make up", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        let first = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [first] }
        _ = await fixture.save(["teardown": "make stop"])
        let approved = try #require(fixture.project.settings.snapshot().pending)
        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: approved.commands))
        #expect(fixture.project.settings.snapshot().isApproved)

        fixture.project.updatePreferences { entry in
            entry.approvedCommands = []
            entry.setupCommand = "make up"
        }
        _ = await fixture.save(["teardown": "make halt"])
        let own = try #require(fixture.project.settings.snapshot().pending)
        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: own.commands))
        #expect(fixture.project.settings.snapshot().isApproved)
    }

    // MARK: - A command removed from the project's file

    /// A file not in the form Drakkar writes, so any rewrite shows in its bytes.
    private static let looseFile = "{ \"setup\":\"make up\",\n  \"teardown\" : \"make down\\n\" }\n"

    private func fileBytes(of fixture: Fixture) throws -> Data {
        try Data(contentsOf: fixture.root.appending(path: WorkspaceConfig.relativePath))
    }

    @Test("A removal leaves the file's bytes as they were until Allow; Allow takes the command out of the file")
    func removalLeavesFile() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        let before = try fileBytes(of: fixture)

        let result = await fixture.save(["teardown": ""])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("keeps running until the user's Allow"))
        #expect(result.text.contains("nothing to commit for it yet"))
        #expect(try fileBytes(of: fixture) == before)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.teardown == "make down\n" && settings.pending?.removals == [.teardown])

        let shown = try #require(settings.pending).commands
        #expect(shown.teardown == nil && shown.setup == "make up")
        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: shown))
        let after = try fileBytes(of: fixture)
        #expect(after != before)
        let config = try WorkspaceConfig.decode(after)
        #expect(config.teardown == nil && config.setup == "make up")
        #expect(fixture.preferences.pendingCommands == nil)
        #expect(fixture.project.settings.snapshot().pending == nil)
    }

    @Test(
        "Removing again changes nothing; sending the file's text back stops the removal; other text waits as a change"
    )
    func removalAgainAndBack() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        let before = try fileBytes(of: fixture)
        #expect(try json(await fixture.save(["teardown": ""]))["note"]?.stringValue?.hasPrefix("Saved") == true)
        #expect(try json(await fixture.save(["teardown": ""]))["note"] == "Nothing changed.")

        #expect(
            try json(await fixture.save(["teardown": "make down"]))["note"]?.stringValue?.hasPrefix("Saved") == true
        )
        #expect(fixture.preferences.pendingCommands == nil)
        #expect(try fileBytes(of: fixture) == before)
        #expect(try json(await fixture.save(["teardown": "make down"]))["note"] == "Nothing changed.")

        _ = await fixture.save(["teardown": ""])
        _ = await fixture.save(["teardown": "make stop"])
        let waiting = try #require(fixture.preferences.pendingCommands)
        #expect(waiting.teardown == "make stop" && !waiting.removes(.teardown))
        #expect(try WorkspaceConfig.decode(try fileBytes(of: fixture)).teardown == "make stop")
    }

    @Test("A mix writes the changed command and keeps the removed one in the file; Allow approves the raw text")
    func mixInFile() async throws {
        let config = #"{"setup": "make up", "teardown": "make down\n"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        let saved = await fixture.save(["setup": "make new", "teardown": ""])
        #expect(saved.text.contains("do not run until then") && !saved.text.contains("keeps running"))
        var file = try WorkspaceConfig.decode(try fileBytes(of: fixture))
        #expect(file.setup == "make new" && file.teardown == "make down\n")

        let settings = fixture.project.settings.snapshot()
        #expect(settings.setup == "make new" && settings.teardown == "make down\n")
        #expect(!settings.isApproved && !settings.runsWithoutAsking)
        let pending = try #require(settings.pending)
        #expect(pending.waiting == [.setup, .teardown] && pending.removals == [.teardown])

        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: pending.commands))
        file = try WorkspaceConfig.decode(try fileBytes(of: fixture))
        #expect(file.setup == "make new" && file.teardown == nil)
        let after = fixture.project.settings.snapshot()
        #expect(after.pending == nil && after.isApproved && after.runsWithoutAsking)
    }

    @Test("A new text keeps its newline through Allow beside a removal: what is approved is what the file holds")
    func allowKeepsNewline() async throws {
        let config = #"{"setup": "make up\n", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        let first = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [first] }
        _ = await fixture.save(["teardown": ""])

        let pending = try #require(fixture.project.settings.snapshot().pending)
        #expect(pending.commands.setup == "make up\n")
        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: pending.commands))
        let after = fixture.project.settings.snapshot()
        #expect(after.approvable?.setup == "make up\n" && after.isApproved)
    }

    @Test("A hand edit of the command in the file drops the removal, so Allow cannot take away the new text")
    func handEditDropsRemoval() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        _ = await fixture.save(["teardown": ""])
        #expect(fixture.project.settings.snapshot().pending != nil)
        try write(WorkspaceConfig.relativePath, #"{"setup": "make up", "teardown": "make other"}"#, in: fixture.root)
        await fixture.project.settings.reload()

        let settings = fixture.project.settings.snapshot()
        #expect(settings.pending == nil && settings.teardown == "make other")
        let stale = WorkspaceCommands(setup: "make up", teardown: nil)
        #expect(!(await fixture.project.settings.allowWorkspaceCommands(shown: stale)))
        #expect(try WorkspaceConfig.decode(try fileBytes(of: fixture)).teardown == "make other")
    }

    @Test("Allow that finds the file changed since it was shown takes nothing out of it")
    func allowStaleFile() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        _ = await fixture.save(["teardown": ""])
        let shown = try #require(fixture.project.settings.snapshot().pending).commands
        try write(WorkspaceConfig.relativePath, #"{"setup": "make new", "teardown": "make down"}"#, in: fixture.root)

        #expect(!(await fixture.project.settings.allowWorkspaceCommands(shown: shown)))
        #expect(try WorkspaceConfig.decode(try fileBytes(of: fixture)).teardown == "make down")
    }

    @Test("A command an agent saves while Allow writes the file keeps waiting; only what the box showed stops")
    func allowKeepsWaitSavedDuringWrite() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        _ = await fixture.save(["teardown": ""])
        let shown = try #require(fixture.project.settings.snapshot().pending).commands

        let allow = Task { await fixture.project.settings.allowWorkspaceCommands(shown: shown) }
        await Task.yield()
        fixture.project.updatePreferences { entry in
            entry.pendingCommands = .waiting(
                .fullSetup,
                as: "make full",
                by: .agent(.claude),
                besides: entry.pendingCommands
            )
        }
        #expect(await allow.value)

        let left = try #require(fixture.preferences.pendingCommands)
        #expect(left.waiting == [.fullSetup])
        #expect(try WorkspaceConfig.decode(try fileBytes(of: fixture)).teardown == nil)
    }

    @Test("Allow that cannot write the file says so and leaves the removal waiting")
    func allowWriteRefused() async throws {
        let root = try projectFolder(config: Self.looseFile)
        let fixture = try await fixture(root: root)
        _ = await fixture.save(["teardown": ""])
        let shown = try #require(fixture.project.settings.snapshot().pending).commands
        let folder = root.appending(path: ".drakkar/workspace").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        #expect(!(await fixture.project.settings.allowWorkspaceCommands(shown: shown)))
        #expect(fixture.project.notice != nil)
        #expect(fixture.preferences.pendingCommands?.removes(.teardown) == true)
        #expect(try WorkspaceConfig.decode(try fileBytes(of: fixture)).teardown == "make down\n")
    }

    @Test("Undo of a removal only stops it waiting, even after a hand edit of the file")
    func undoRemovalAfterHandEdit() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        _ = await fixture.save(["teardown": ""])
        let edited = #"{"setup": "make hand", "teardown": "make down"}"#
        try write(WorkspaceConfig.relativePath, edited, in: fixture.root)

        await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
        #expect(fixture.app.workspaceNotices.allSatisfy { $0.kind != .undoFailed })
        #expect(fixture.preferences.pendingCommands == nil)
        #expect(try fileBytes(of: fixture) == Data(edited.utf8))
    }

    @Test("Undo of a mix puts the file back and stops both waiting")
    func undoMix() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        let before = try fileBytes(of: fixture)
        _ = await fixture.save(["setup": "make new", "teardown": ""])
        #expect(try fileBytes(of: fixture) != before)

        await fixture.app.appNotices.undoWorkspaceSettings(try #require(fixture.app.workspaceNotices.first))
        #expect(try fileBytes(of: fixture) == before)
        #expect(fixture.preferences.pendingCommands == nil)
    }

    @Test("After Run in Run this setup? the new text's box goes and the commands run; the removal still waits")
    func runAnswersNewTextOfMix() async throws {
        let config = #"{"setup": "make up", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        _ = await fixture.save(["setup": "make new", "teardown": ""])
        let running = try #require(fixture.project.settings.snapshot().approvable)
        fixture.harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make new", commands: running, origin: .agent(.claude))
        }
        await fixture.project.creations.newWorkspace(agent: .claude)
        let question = try #require(fixture.project.setups.approval)
        #expect(question.commands == running)

        await fixture.project.setups.approveSetup(hash: question.hash)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.isApproved && settings.runsWithoutAsking)
        #expect(settings.pending?.waiting == [.teardown])
        #expect(settings.teardown == "make down")
    }

    @Test("With a changed script and an open question Allow of a removal takes it out and asks about what is left")
    func removalLeavesQuestionOverChangedScript() async throws {
        let root = try projectFolder(config: #"{"setup": "sh .drakkar/workspace/s.sh", "teardown": "make down"}"#)
        try write(".drakkar/workspace/s.sh", "echo one\n", in: root)
        let fixture = try await fixture(root: root)
        let first = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [first] }
        _ = await fixture.save(["teardown": ""])
        try write(".drakkar/workspace/s.sh", "echo two\n", in: root)
        await fixture.project.settings.reload()

        let settings = fixture.project.settings.snapshot()
        #expect(!settings.isApproved && settings.changedScripts == [".drakkar/workspace/s.sh"])
        let running = try #require(settings.approvable)
        fixture.harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "sh .drakkar/workspace/s.sh", commands: running, origin: .repository)
        }
        await fixture.project.creations.newWorkspace(agent: .claude)
        #expect(fixture.project.setups.approval != nil)

        fixture.harness.worktrees.checksApproval.withLock { $0 = true }
        #expect(await fixture.project.settings.allowWorkspaceCommands(shown: try #require(settings.pending).commands))
        let question = try #require(fixture.project.setups.approval)
        #expect(question.commands != running && question.commands.teardown == nil)
        #expect(fixture.harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        let after = fixture.project.settings.snapshot()
        #expect(after.teardown == nil && !after.isApproved)
    }

    /// `ivroshe` without git holding `api` and `web`, opened, with a shell pane in its main checkout standing
    /// for its agent.
    private func folderOnDisk() async throws -> Folder {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web"],
            hostPreferences: true,
            hostRunLog: true
        )
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("ivroshe"))
        let pane = try #require(root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first)
        return Folder(disk: disk, root: root, tools: DrakkarTools(app: disk.app), agent: pane.agentID)
    }

    @Test("With project the agent's commands wait in that project's settings; the notice is the folder window's")
    func savesProjectOfFolder() async throws {
        let folder = try await folderOnDisk()
        let (disk, root, tools, agent) = (folder.disk, folder.root, folder.tools, folder.agent)
        let api = try #require(root.members.first { $0.project.name == "api" })
        let revision = api.settings.revision
        let saved = await tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["project": "API", "setup": "npm ci"],
            agentID: agent
        )
        #expect(!saved.isError, "\(saved.text)")
        #expect(api.settings.snapshot().setup == "npm ci")
        #expect(disk.app.preferences.preferences(for: api.project.root).pendingCommands?.waiting == [.setup])
        #expect(disk.app.preferences.preferences(for: root.project.root).pendingCommands == nil)
        #expect(api.settings.revision == revision + 1)
        let notice = try #require(disk.app.workspaceNotices.first)
        #expect(notice.windowID == disk.app.appWindows.window(of: root)?.id)
        #expect(PathKey.normalized(notice.project) == PathKey.normalized(api.project.root))
        #expect(notice.title == "Workspaces set up · api")

        let unknown = await tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["project": "docs", "setup": "make"],
            agentID: agent
        )
        #expect(unknown.isError)
        #expect(unknown.text == "docs is not a project of ivroshe: its projects are api and web.")
        #expect(disk.app.workspaceNotices.count == 1)
    }

    @Test("The folder's summary names a project's synced and copied lines that wait for Allow beside its commands")
    func folderSummaryNamesWaitingSync() async throws {
        let folder = try await folderOnDisk()
        try folder.disk.write(".env", "text\n", in: folder.disk.repo("ivroshe/api"))
        try folder.disk.write(".env.testing", "text\n", in: folder.disk.repo("ivroshe/api"))
        let saved = await folder.tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: [
                "project": "api", "setup": "npm ci", "copy": [["path": ".env", "mode": "sync"], ".env.testing"],
            ],
            agentID: folder.agent
        )
        #expect(!saved.isError, "\(saved.text)")
        let summary = await folder.tools.call(
            tool: WorkspaceSettingsMCPTools.workspaceSettings,
            arguments: [:],
            agentID: folder.agent
        )
        let projects = try #require(try json(summary)["projects"]?.arrayValue)
        let api = try #require(projects.first { $0["project"] == "api" })
        #expect(api["waiting_for_allow"]?["sync"] == [".env"])
        #expect(api["waiting_for_allow"]?["copy"] == [".env.testing"])
        #expect(api["waiting_for_allow"]?["commands"] == ["setup"])
        #expect(projects.first { $0["project"] == "web" }?["waiting_for_allow"] == nil)
    }

    @Test("The folder without git takes no commands and only first-level entries; a first-level one is saved")
    func plainFolderSettings() async throws {
        let folder = try await folderOnDisk()
        let (disk, root, tools, agent) = (folder.disk, folder.root, folder.tools, folder.agent)
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await tools.call(
                tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                arguments: arguments,
                agentID: agent
            )
        }
        let commands = await save(["setup": "make"])
        #expect(commands.isError)
        #expect(
            commands.text
                == "ivroshe has no setup, full setup or teardown of its own: its workspaces only copy or sync its "
                + "files. Pass project to save a project's commands: api and web."
        )
        let nested = await save(["copy": [".idea/", "config/local.yml"]])
        #expect(nested.isError)
        #expect(nested.text.hasPrefix("Nothing was saved: config/local.yml: \(PlainRootCopies.nestedReason)."))
        #expect(disk.app.preferences.preferences(for: root.project.root).copyPaths == nil)

        let firstLevel = await save(["copy": [".idea/", ["path": "notes", "mode": "sync"]]])
        #expect(!firstLevel.isError, "\(firstLevel.text)")
        #expect(try json(firstLevel)["not_synced"] == nil)
        #expect(root.settings.snapshot().copy == [".idea/"])
        #expect(root.settings.snapshot().sync == ["notes"])
    }

    @Test("project in a project of one repository is refused unless it names that project")
    func projectOfOneRepository() async throws {
        let fixture = try await fixture(root: try projectFolder())
        let other = await fixture.save(["project": "web", "setup": "npm ci"])
        #expect(other.isError)
        #expect(other.text.hasPrefix("`project` is only for a folder of several repositories;"))
        let own = await fixture.save(["project": .string(fixture.project.project.name), "setup": "npm ci"])
        #expect(!own.isError, "\(own.text)")
    }

    // MARK: - Helpers

    private func json(_ result: MCPToolResult) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
    }

    /// A project folder, with `.drakkar/workspace/workspace.json` when `config` is given.
    private func projectFolder(config: String? = nil) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-ws-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let config { try write(WorkspaceConfig.relativePath, config, in: root) }
        return root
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
