import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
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
        var edits: [PendingWorkspaceCommands.Command: WorkspaceConfigChange<String>]? {
            preferences.commandsRequest?.change.edits
        }
        var asked: AskedWorkspaceCommands? { project.settings.snapshot().asked }

        var requestNotices: [AgentRequestNotice] { app.requestNotices }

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
        #expect(names.contains(FlowMCPTools.flowFileSave) && names.isSuperset(of: DrakkarMCPTools.names))
    }

    @Test("On this Mac the agent's commands wait beside the user's, which run; the copy list applies, with its Undo")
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
                == "Saved on this Mac. The copy list applies now. The commands are not changed yet: setup waits for "
                + "the "
                + "user's Allow. Until then setup works as before. Tell the user to click Allow in Workspace settings."
        )
        #expect(try json(result)["dropped"] == nil)

        let saved = fixture.preferences
        #expect(saved.setupCommand == "make mine")
        #expect(saved.teardownCommand == "make down")
        #expect(fixture.edits == [.setup: .set("npm ci")] && saved.pendingCommands == nil)
        #expect(saved.copyPaths == [".env*", "vendor/"])
        #expect(saved.workspaceSetupAnswered)
        #expect(fixture.project.settings.revision > revision)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.setup == "make mine" && settings.teardown == "make down" && settings.runsWithoutAsking)

        let notice = try #require(fixture.app.workspaceNotices.first)
        let name = fixture.project.project.name
        #expect(notice.title == "Workspaces set up · \(name)")
        #expect(notice.detail == "\(name) · \(fixture.project.mainName)")
        #expect(notice.agent == .claude && PathKey.normalized(notice.project) == PathKey.normalized(fixture.root))
        let window = try #require(fixture.app.appWindows.window(of: fixture.project))
        #expect(fixture.app.workspaceNotices(in: window) == [notice])

        let request = try #require(fixture.requestNotices.first)
        #expect(request.title == "Claude wants to change a command · Setup" && !request.isWhole)
        #expect(request.id == saved.commandsRequest?.id && request.place.contains(fixture.project.mainName))
        #expect(saved.commandsRequest?.author.place == "\(name) · \(fixture.project.mainName)")
    }

    @Test("Decline on the notice forgets the request; an answer on a notice whose request was replaced does nothing")
    func declineOnNotice() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { $0.setupCommand = "make mine" }
        _ = await fixture.save(["setup": "npm ci"])
        let first = try #require(fixture.requestNotices.first)
        _ = await fixture.save(["teardown": "make down"])
        #expect(!fixture.app.waits(first))
        await #expect(throws: AgentRequestGone.self) {
            try await fixture.app.appNotices.decline(first.id, about: fixture.root)
        }
        #expect(fixture.edits == [.setup: .set("npm ci"), .teardown: .set("make down")])

        let second = try #require(fixture.requestNotices.first { fixture.app.waits($0) })
        #expect(second.title == "Claude wants to change commands · Setup and teardown")
        await fixture.app.decline(second)
        #expect(fixture.preferences.commandsRequest == nil && fixture.preferences.setupCommand == "make mine")
        #expect(!fixture.app.waits(second))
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
                + "The commands are not changed yet: setup waits for the user's Allow. The new setup does not run "
                + "until "
                + "then. Tell the user to click Allow in Workspace settings."
        )
        #expect(fixture.preferences.copyPaths == [".env"])
        #expect(fixture.project.settings.snapshot().copy == ["vendor/"])
        #expect(fixture.edits == [.setup: .set("npm ci")])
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
        #expect(fixture.edits == [.teardown: .set("make down")])
        #expect(saved.copyPaths == ["vendor/"])

        _ = await fixture.save(["copy": [".env"]])
        saved = fixture.preferences
        #expect(fixture.edits == [.teardown: .set("make down")])
        #expect(saved.copyPaths == [".env"])

        _ = await fixture.save(["teardown": ""])
        saved = fixture.preferences
        #expect(saved.commandsRequest == nil)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == nil)

        let again = await fixture.save(["setup": "make mine"])
        #expect(try json(again)["note"]?.stringValue == "Nothing changed.")
    }

    @Test("A command sent as the user's own text does not wait; the other one the agent changed still does")
    func ownTextDoesNotWait() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { $0.setupCommand = "make mine" }
        _ = await fixture.save(["setup": "npm ci", "teardown": "make down"])
        #expect(fixture.asked?.changed == [.setup, .teardown])

        _ = await fixture.save(["setup": "make mine\n", "teardown": "make down"])
        #expect(fixture.edits == [.teardown: .set("make down")])
        let settings = fixture.project.settings.snapshot()
        #expect(settings.setup == "make mine" && settings.teardown == nil && settings.asked?.added == [.teardown])
    }

    @Test("In the project's file only the copy list changes until Allow, other keys stay; Undo puts the bytes back")
    func projectFile() async throws {
        let original = "{\n  \"setup\": \"make up\",\n  \"custom\": 1\n}\n"
        let root = try projectFolder(config: original)
        try await git(["init", "-q"], in: root)
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["setup": "npm ci", "copy": ["vendor/"]])
        #expect(!result.isError, "\(result.text)")
        #expect(
            try json(result)["note"]?.stringValue
                == "Saved to .drakkar/workspace/workspace.json. The copy list applies now. The commands are not "
                + "changed "
                + "yet: setup waits for the user's Allow. Until then setup works as before. Tell the user to click "
                + "Allow "
                + "in Workspace settings."
        )
        let file = root.appending(path: WorkspaceConfig.relativePath)
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["setup"] as? String == "make up")
        #expect(written?["copy"] as? [String] == ["vendor/"])
        #expect(written?["custom"] as? Int == 1)
        #expect(fixture.edits == [.setup: .set("npm ci")] && fixture.preferences.setupCommand == nil)
        let settings = fixture.project.settings.snapshot()
        #expect(settings.source == .repoFile && settings.setup == "make up" && settings.asked != nil)

        let revision = fixture.project.settings.revision
        let notice = try #require(fixture.app.workspaceNotices.first)
        await fixture.app.appNotices.undoWorkspaceSettings(notice)
        #expect(try Data(contentsOf: file) == Data(original.utf8))
        // Undo is of what applied at once: the request has its own answer.
        #expect(fixture.edits == [.setup: .set("npm ci")])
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
        let claude = ["CLAUDE.md", ".claude", "CLAUDE.local.md", "AGENTS.md"]
        #expect(roots == ["notes"] + claude + [".codex", ".agents", "AGENTS.override.md"])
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
                == "Saved on this Mac. The copy list applies now, but for its entries in waiting, which wait for the "
                + "user's Allow."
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
            #expect(saved.commandsRequest != nil && saved.pendingLines.isEmpty)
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
        #expect(fixture.preferences.commandsRequest == nil && fixture.preferences.copyPaths == nil)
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
        #expect(saved.commandsRequest != nil && saved.copyPaths == nil && saved.setupCommand == "make mine")
        #expect(fixture.project.settings.revision == revision + 1)
        #expect(fixture.app.workspaceNotices.isEmpty)

        _ = await fixture.save(["copy": ["vendor/"]])
        let notice = try #require(fixture.app.workspaceNotices.first)
        // The user's Done with a copy list of their own.
        fixture.project.settings.saveWorkspaceSettings(setup: "make mine", teardown: nil, copy: ["mine/"])
        await fixture.app.appNotices.undoWorkspaceSettings(notice)
        saved = fixture.preferences
        #expect(saved.copyPaths == ["mine/"])
        let problem = try #require(fixture.app.workspaceNotices.first)
        #expect(problem.kind == .undoFailed && problem.title == "Couldn’t undo: it changed since")
        #expect(fixture.app.workspaceNotices.count == 1)
    }

    @Test("A command moved from the file blocks as before while an agent's request about another waits beside it")
    func movedBesideRequest() async throws {
        let config = #"{"setup": "make up\n", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        fixture.project.updatePreferences { $0.teardownCommand = "make down" }
        #expect(await fixture.project.settings.moveWorkspaceSettingsToThisMac())
        #expect(fixture.project.settings.snapshot().pending?.by == .projectFile)

        let result = await fixture.save(["teardown": "make stop"])
        #expect(!result.isError, "\(result.text)")
        let moved = PendingWorkspaceCommands(by: .projectFile, setup: "make up", teardown: nil, waiting: [.setup])
        #expect(fixture.preferences.pendingCommands == moved && fixture.edits == [.teardown: .set("make stop")])

        #expect(await fixture.project.settings.answerAllow(try #require(fixture.asked)))
        #expect(fixture.preferences.pendingCommands == moved)
        #expect(fixture.preferences.teardownCommand == "make stop")
        // The box did not show the moved command, so its Allow does not answer for it.
        let settings = fixture.project.settings.snapshot()
        #expect(settings.pending?.by == .projectFile && settings.origin == .projectFile && !settings.isApproved)
    }

    @Test("With Workspace settings open there is no notice; the sheet reads the agent's request")
    func sheetOpen() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.settings.openCount += 1
        let revision = fixture.project.settings.revision
        _ = await fixture.save(["setup": "npm ci"])
        #expect(fixture.app.workspaceNotices.isEmpty && fixture.requestNotices.isEmpty)
        #expect(fixture.project.settings.revision == revision + 1)
        #expect(fixture.asked?.commands.setup == "npm ci")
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
        #expect(fixture.edits == [.fullSetup: .set("bash .drakkar/workspace/db.sh")])
        #expect(fixture.preferences.fullSetupCommand == nil)
        let settings = project.settings.snapshot()
        #expect(settings.fullSetup == nil && settings.setup == "make mine" && settings.runsWithoutAsking)

        let refused = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: runFull,
            agentID: fixture.agent
        )
        #expect(refused.isError && refused.text.contains("waits for the user's Allow"), "\(refused.text)")
        #expect(project.setups.approvals.isEmpty)

        #expect(await project.settings.answerAllow(try #require(fixture.asked)))
        let allowed = fixture.preferences
        #expect(allowed.commandsRequest == nil && allowed.commandsCheckScripts)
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

    @Test("run_workspace_setup is refused while an agent's change of a working setup waits; a removal refuses nothing")
    func runRefusedWhileAsked() async throws {
        let fixture = try await fixture(root: try projectFolder())
        fixture.project.updatePreferences { $0.setupCommand = "make mine" }
        await fixture.project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(fixture.project.workspaces.first)
        let run = {
            await fixture.tools.call(
                tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
                arguments: ["workspace": .string(fixture.project.toolName(of: workspace))],
                agentID: fixture.agent
            )
        }
        _ = await fixture.save(["setup": "npm ci"])
        let refused = await run()
        #expect(
            refused.text
                == "Not run: the setup you, the agent, saved waits for the user's Allow in Workspace settings; until "
                + "then this would run the old commands. Tell the user."
        )
        #expect(refused.isError && fixture.harness.worktrees.setupRuns.withLock { $0 }.isEmpty)

        _ = await fixture.save(["setup": ""])
        #expect(fixture.edits == [.setup: .clear])
        fixture.harness.worktrees.setupResult.withLock { $0 = .finished(ProcessResult(status: 0)) }
        let ran = await run()
        #expect(!ran.isError, "\(ran.text)")
        #expect(fixture.harness.worktrees.setupRuns.withLock { $0 } == [workspace.path])
    }

    @Test("In the project's file full_setup is written as fullSetup by Allow; other keys stay")
    func fullSetupInFile() async throws {
        let root = try projectFolder(config: "{\n  \"setup\": \"make up\"\n}\n")
        let fixture = try await fixture(root: root)
        let result = await fixture.save(["full_setup": "make full"])
        #expect(!result.isError, "\(result.text)")
        #expect(try WorkspaceConfig.decode(try fileBytes(of: fixture)).fullSetup == nil)
        #expect(await fixture.project.settings.answerAllow(try #require(fixture.asked)))
        let written = try JSONSerialization.jsonObject(with: try fileBytes(of: fixture)) as? [String: Any]
        #expect(written?["fullSetup"] as? String == "make full" && written?["setup"] as? String == "make up")
        let settings = fixture.project.settings.snapshot()
        #expect(settings.source == .repoFile && settings.fullSetup == "make full" && settings.asked == nil)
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
        try write(WorkspaceConfig.relativePath, #"{"setup": "make hand", "teardown": "make down"}"#, in: fixture.root)
        await fixture.project.settings.reload()

        let asked = try #require(fixture.asked)
        #expect(asked.changed == [.teardown] && asked.commands.setup == "make hand")
        #expect(await fixture.project.settings.answerAllow(asked))
        let after = fixture.project.settings.snapshot()
        #expect(after.asked == nil && after.teardown == "make stop" && !after.isApproved && !after.runsWithoutAsking)
    }

    @Test("Allow in the file approves the set when the others were approved before or are the user's own text")
    func allowApprovesKnownCommands() async throws {
        let config = #"{"setup": "make up", "teardown": "make down"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        let first = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [first] }
        _ = await fixture.save(["teardown": "make stop"])
        #expect(await fixture.project.settings.answerAllow(try #require(fixture.asked)))
        #expect(fixture.project.settings.snapshot().isApproved)

        fixture.project.updatePreferences { entry in
            entry.approvedCommands = []
            entry.setupCommand = "make up"
        }
        _ = await fixture.save(["teardown": "make halt"])
        #expect(await fixture.project.settings.answerAllow(try #require(fixture.asked)))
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
        #expect(result.text.contains("Until then teardown works as before."))
        #expect(try fileBytes(of: fixture) == before)
        #expect(fixture.project.settings.snapshot().teardown == "make down\n")

        let asked = try #require(fixture.asked)
        #expect(asked.verb == .remove && asked.commands.teardown == nil && asked.commands.setup == "make up")
        #expect(await fixture.project.settings.answerAllow(asked))
        let after = try fileBytes(of: fixture)
        #expect(after != before)
        let config = try WorkspaceConfig.decode(after)
        #expect(config.teardown == nil && config.setup == "make up")
        #expect(fixture.preferences.commandsRequest == nil)
    }

    @Test("Asking again changes nothing and says what waits; sending the file's text back leaves nothing waiting")
    func removalAgainAndBack() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        let before = try fileBytes(of: fixture)
        _ = await fixture.save(["teardown": ""])
        let request = fixture.preferences.commandsRequest
        let again = try json(await fixture.save(["teardown": ""]))["note"]?.stringValue
        #expect(again?.hasPrefix("Nothing changed. The commands are not changed yet: teardown waits") == true)
        #expect(fixture.preferences.commandsRequest == request)

        #expect(!(await fixture.save(["teardown": "make down"])).isError)
        #expect(fixture.preferences.commandsRequest == nil)
        #expect(try json(await fixture.save(["teardown": "make down"]))["note"] == "Nothing changed.")

        _ = await fixture.save(["teardown": ""])
        _ = await fixture.save(["teardown": "make stop"])
        #expect(fixture.edits == [.teardown: .set("make stop")])
        #expect(try fileBytes(of: fixture) == before)
    }

    @Test("A mix waits as one request over the file; Allow writes both and approves what the file then holds")
    func mixInFile() async throws {
        let config = #"{"setup": "make up", "teardown": "make down\n", "fullSetup": "make full\n"}"#
        let fixture = try await fixture(root: try projectFolder(config: config))
        let first = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [first] }
        _ = await fixture.save(["setup": "make new", "teardown": ""])
        #expect(try fileBytes(of: fixture) == Data(config.utf8))
        #expect(fixture.project.settings.snapshot().runsWithoutAsking)
        let asked = try #require(fixture.asked)
        #expect(asked.changed == [.setup, .teardown] && asked.verb == .change)

        #expect(await fixture.project.settings.answerAllow(asked))
        let file = try WorkspaceConfig.decode(try fileBytes(of: fixture))
        #expect(file.setup == "make new" && file.teardown == nil && file.fullSetup == "make full\n")
        let after = fixture.project.settings.snapshot()
        #expect(after.approvable?.fullSetup == "make full\n" && after.isApproved && after.runsWithoutAsking)
    }

    @Test("What an agent asks for while Allow writes the file keeps waiting")
    func allowKeepsRequestDuringWrite() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        _ = await fixture.save(["teardown": ""])
        let shown = try #require(fixture.asked)
        let allow = Task { await fixture.project.settings.answerAllow(shown) }
        #expect(await eventually { (try? WorkspaceConfig.decode(try fileBytes(of: fixture)).teardown) == nil })
        fixture.project.updatePreferences { $0.ask([.fullSetup: "make full"]) }
        _ = await allow.value
        #expect(fixture.edits == [.fullSetup: .set("make full")])
    }

    @Test("workspace_settings tells the working commands and, apart, the ones an agent asks for")
    func readsBoth() async throws {
        let fixture = try await fixture(root: try projectFolder(config: Self.looseFile))
        _ = await fixture.save(["setup": "make new", "teardown": ""])
        let read = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.workspaceSettings,
            arguments: [:],
            agentID: fixture.agent
        )
        let settings = try #require(try json(read)["settings"])
        #expect(settings["setup"] == "make up" && settings["teardown"] == "make down\n")
        let request = settings["waiting_for_allow"]?["request"]
        #expect(request?["setup"] == "make new" && request?["teardown"] == "")
        #expect(request?["note"] == "Until then setup and teardown work as before.")
        #expect(request?["by"]?.stringValue?.hasPrefix("Claude in ") == true)
        #expect(settings["commands"]?.stringValue?.contains("a change of setup and teardown waits") == true)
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
        #expect(api.settings.snapshot().asked?.commands.setup == "npm ci")
        #expect(disk.app.preferences.preferences(for: root.project.root).commandsRequest == nil)
        #expect(api.settings.revision == revision + 1)
        let notice = try #require(disk.app.requestNotices.first)
        #expect(notice.subject == .workspaceCommands(project: api.project.root))
        #expect(notice.title == "shell wants to add a command · Setup of api")

        let unknown = await tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["project": "docs", "setup": "make"],
            agentID: agent
        )
        #expect(unknown.isError)
        #expect(unknown.text == "docs is not a project of ivroshe: its projects are api and web.")
        #expect(disk.app.workspaceNotices.isEmpty)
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
        #expect(api["waiting_for_allow"]?["request"]?["setup"] == "npm ci" && api["setup"] == .null)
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
