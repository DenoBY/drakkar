import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `create_workspaces` of a server's agent: the engine makes each child workspace, runs its setup as the Mac allowed it
/// and starts the child's agent itself, with no Mac; a setup the user has not approved waits for the Mac's answer.
@Suite("Workspaces a server's agent creates")
struct WorkspaceCreateToolTests {
    private static let task = #"[{"task":"Build the login form.","name":"Login form","backlog_task":1}]"#

    @Test("No workspace is made until the Mac told its settings, nor while they forbid it")
    func refusedUntilAllowed() async throws {
        let server = try await ToolServer()
        let untold = await server.create(Self.task)
        #expect(untold.isError && untold.text == WorkspaceCreationWords.settingsNotTold)
        try await server.tell(canCreate: false)
        let off = await server.create(Self.task)
        #expect(off.isError && off.text == WorkspaceCreationWords.creationOff)
        // A project the Mac told nothing of goes without its setup and copy list: no workspace.
        _ = try await server.client.call(
            .agentSettings,
            MacAgentSettings(canCreateWorkspaces: true, branchTypes: ["feature"], projects: [])
        )
        let untoldProject = await server.create(Self.task)
        #expect(untoldProject.isError && untoldProject.text == WorkspaceCreationWords.projectSettingsNotTold("shop"))
        await server.finish()
    }

    @Test("A child is made with its branch, its task goes in progress there and its agent starts on it in a session")
    func childAgentStarts() async throws {
        let server = try await ToolServer()
        try await server.tell()
        let backlog = HostBacklogStorage(client: server.client)
        let project = PathKey.normalized(server.repository)
        _ = try await server.client.agentTool(
            AgentToolParams(agentID: "main", tool: BacklogMCPTools.backlogAdd, arguments: ["title": "Login"])
        )
        // Followed, as a window that shows the project does: the list is kept until its watches tell a change.
        _ = try await server.engine.lists.list(server.repository, origin: "window")
        let answer = await server.create(Self.task)
        #expect(!answer.isError, "\(answer.text)")
        // The agent's next call finds the child at once, whenever the watches tell of it.
        let status = await server.call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"login-form"}"#)
        #expect(!status.isError, "\(status.text)")
        #expect(answer.text.contains(#""workspace":"login-form""#), "\(answer.text)")
        #expect(answer.text.contains(#""branch":"feature/login-form""#), "\(answer.text)")
        #expect(answer.text.contains(#""status":"setting_up""#), "\(answer.text)")
        #expect(answer.text.contains(WorkspaceCreationWords.reportsNote))
        // The project was never set up: the line the Mac's agents read says what its workspaces miss.
        #expect(
            answer.text.hasSuffix(
                "\n" + WorkspaceCreationWords.reportsNote + "\n"
                    + "Workspaces of shop aren't set up: they get only the branch and synced files. The user sets them "
                    + "up in Drakkar's Workspace settings, or asks you to with save_workspace_settings."
            ),
            "\(answer.text)"
        )
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        #expect(started.workspace.folder.contains("/ws-1"))
        #expect(started.session == TerminalSessionID(rawValue: "session-1"))
        #expect(started.requester == "main")
        let opened = try #require(server.terminals.opened.withLock { $0.first })
        #expect(opened.command?.last == "Build the login form.")
        #expect(opened.environment["DRAKKAR_AGENT_ID"] == started.agentID)
        #expect(opened.environment[WorkspaceEnvironment.workspace] != nil)
        #expect(server.engine.workspace(ofAgent: started.agentID)?.folder == started.workspace.folder)
        let task = await backlog.load(project: project)?.task(1)
        #expect(task?.status == .inProgress, "\(String(describing: task))")
        #expect(task?.link?.workspace?.path == PathKey.normalized(URL(filePath: started.workspace.folder)))
        // The name is taken now: a second call is refused for it.
        let again = await server.create(#"[{"task":"Again.","name":"login-form"}]"#)
        #expect(again.isError && again.text.contains("Pick another name."), "\(again.text)")
        // A client that closes its pane lets the engine forget it.
        _ = try await server.client.call(.agentForget, AgentForgetParams(agentID: started.agentID))
        #expect(await eventually { await server.engine.isolated { $0.creations.starts.started.isEmpty } })
        await server.finish()
    }

    @Test("A name whose branch a workspace deleted moments ago holds in the trash says so, as the Mac's window does")
    func nameOfTrashedWorkspace() async throws {
        let server = try await ToolServer()
        try await server.tell()
        _ = try await TempRepository.git(["branch", "feature/login-form"], in: server.repository)
        let folder = server.repository.deletingLastPathComponent().appending(path: "ws-3", directoryHint: .isDirectory)
        let record = TrashedWorktree(
            entry: "a1",
            originalPath: folder.path(percentEncoded: false),
            trashFolder: folder.deletingLastPathComponent().appending(path: ".trash").path(percentEncoded: false),
            projectRoot: server.repository.path(percentEncoded: false),
            commonDir: server.repository.appending(path: ".git").path(percentEncoded: false),
            gitdirID: "ws-3",
            branch: "feature/login-form",
            branchTip: nil,
            deleteBranch: .merged,
            deletedAt: Date(),
            batch: UUID(),
            sequence: 0
        )
        await server.engine.deleter.trash.keep([record], batch: record.batch)
        let answer = await server.create(#"[{"task":"Again.","name":"login-form"}]"#)
        #expect(
            answer.isError
                && answer.text.contains(
                    "Branch feature/login-form in shop belongs to workspace login-form, deleted moments ago and kept in "
                        + "the trash for the user's Undo for "
                ),
            "\(answer.text)"
        )
        await server.engine.deleter.trash.stop()
        await server.finish()
    }

    @Test("A setup the user has not approved waits; the agent starts once the Mac tells it approved")
    func setupWaitsForTheMac() async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await ToolServer(setupFile: config)
        try await server.tell()
        let answer = await server.create(#"[{"task":"Fix it.","name":"fix-it","type":"fix"}]"#)
        #expect(answer.text.contains(#""status":"waiting_for_setup_approval""#), "\(answer.text)")
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        #expect(wait.commands.setup?.contains("echo ready") == true)
        #expect(await server.engine.isolated { $0.creations.starts.started.isEmpty })
        let waiting = await server.call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"fix-it"}"#)
        #expect(waiting.text.contains(#""setup":"waiting_for_approval""#), "\(waiting.text)")
        var preferences = ProjectPreferences(root: server.repository)
        preferences.approvedCommands = [wait.commands]
        try await server.tell(preferences: preferences)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        #expect(await server.engine.isolated { $0.creations.starts.waiting.isEmpty })
        let ready = await server.call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"fix-it"}"#)
        #expect(ready.text.contains(#""setup":"ok""#), "\(ready.text)")
        await server.finish()
    }

    @Test("A child's failed setup: its status says failed with the end of the setup's output")
    func failedSetupInStatus() async throws {
        let server = try await ToolServer()
        var preferences = ProjectPreferences(root: server.repository)
        preferences.setupCommand = "echo broke; exit 3"
        preferences.workspaceSetupAnswered = true
        try await server.tell(preferences: preferences)
        let answer = await server.create(#"[{"task":"Fix it.","name":"fix-it","type":"fix"}]"#)
        #expect(!answer.isError, "\(answer.text)")
        let failed = try #require(
            await eventuallyRead {
                let status = await server.call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"fix-it"}"#)
                return status.text.contains(#""setup":"failed""#) ? status.text : nil
            }
        )
        #expect(failed.contains(#""setup_error":"broke"#), "\(failed)")
        await server.finish()
    }

    @Test("The same call repeated gets the workspaces it made with their status now, not new ones")
    func repeatedCall() async throws {
        let server = try await ToolServer()
        try await server.tell()
        let tasks = #"[{"task":"Fix it.","name":"fix-it"}]"#
        let first = await server.create(tasks)
        #expect(first.text.contains(#""status":"setting_up""#), "\(first.text)")
        #expect(await eventually { await server.engine.isolated { $0.creations.starts.started.count } == 1 })
        let again = await server.create(tasks)
        #expect(!again.isError && again.text.contains(#""workspace":"fix-it""#), "\(again.text)")
        #expect(again.text.contains(#""status":"created""#), "\(again.text)")
        #expect(!again.text.contains(WorkspaceCreationWords.inProgressNote), "\(again.text)")
        #expect(await server.engine.isolated { $0.creations.starts.started.count } == 1)
        // A call of other tasks is a call of its own: the name is taken.
        let other = await server.create(#"[{"task":"Fix it.","name":"fix-it","type":"fix"}]"#)
        #expect(other.isError, "\(other.text)")
        await server.finish()
    }

    @Test("A marker's change is in the engine's list once it returns, before the watches tell of it")
    func markerChangeListedAtOnce() async throws {
        let server = try await ToolServer()
        try await server.tell()
        _ = try await server.engine.lists.list(server.repository, origin: "window")
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let key = PathKey.normalized(URL(filePath: started.workspace.folder, directoryHint: .isDirectory))
        let marker = { () async -> DrakkarWorktreeMarker? in
            await server.engine.lists.current(of: server.repository)?.entries.first {
                PathKey.normalized($0.worktree.path) == key
            }?.marker
        }
        #expect(await eventually { await marker() != nil })

        try await server.engine.maker.changeMarker(
            of: URL(filePath: started.workspace.folder, directoryHint: .isDirectory),
            .standIn(AgentSeat(pane: "pane-new", session: "sess-new"))
        )
        #expect(await marker()?.standIn?.pane == "pane-new")
        await server.finish()
    }

    @Test("The agents the engine started and the setups that wait are there again after the daemon restarts")
    func startsSurviveARestart() async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await ToolServer(setupFile: config, ignored: ["*.txt"], keepsState: true)
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        var approved = ProjectPreferences(root: server.repository)
        approved.approvedCommands = [wait.commands]
        try await server.tell(preferences: approved)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        try await server.tell()
        _ = await server.create(#"[{"task":"Add a test.","name":"add-test"}]"#)
        let waiting = try #require(
            await eventuallyRead {
                await server.engine.isolated { $0.creations.starts.waiting.values.first { $0.wait != wait } }
            }
        )
        let restarted = server.restartedEngine()
        #expect(await restarted.isolated { $0.creations.starts.started[started.agentID] } == started)
        // Its agent's tools find its place again.
        #expect(restarted.workspace(ofAgent: started.agentID)?.folder == started.workspace.folder)
        #expect(await restarted.isolated { $0.creations.starts.waiting.values.map(\.wait) } == [waiting.wait])
        // The Mac's answer that reaches the restarted engine starts the waiting child's agent.
        await restarted.useAgentFiles(
            AgentLaunchFiles(
                hookURL: "http://127.0.0.1:4100/hook",
                token: "secret-token",
                settings: server.root.appending(path: "support/claude-hooks.json"),
                mcpConfig: nil
            ),
            for: .claude
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "restarted", name: "Restarted"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await restarted.connectInMemory())
        // The child that waits still holds its creator, as before the restart.
        _ = try await HostWorkspaceMaker(client: client).layout(
            for: server.repository,
            root: server.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        await restarted.isolated { await $0.work.countWork(on: $0) }
        let folder = PathKey.normalized(URL(filePath: waiting.wait.workspace, directoryHint: .isDirectory))
        let child = await restarted.isolated { $0.work.waits.count.children.first { $0.child.folder == folder } }
        #expect(child?.child.isPreparing == true)
        _ = try await client.call(
            .agentSettings,
            MacAgentSettings(canCreateWorkspaces: true, branchTypes: ["feature"], projects: [approved])
        )
        #expect(await eventually { await restarted.isolated { $0.creations.starts.started.count } == 2 })
        #expect(await restarted.isolated { $0.creations.starts.waiting.isEmpty })
        await client.disconnect()
        await server.finish()
    }

    @Test("A setup the user skipped does not run, and the agent starts without it")
    func skippedSetup() async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await ToolServer(setupFile: config)
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        var preferences = ProjectPreferences(root: server.repository)
        preferences.skippedCommands = [wait.commands]
        try await server.tell(preferences: preferences)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(!FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        await server.finish()
    }

    @Test("Skipped commands wait while a child of the project waits for a question about them, as on the Mac")
    func skippedJoinsOpenQuestion() async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await ToolServer(setupFile: config)
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        var skipped = ProjectPreferences(root: server.repository)
        skipped.skippedCommands = [wait.commands]
        let gate = { [skipped] (project: URL) in
            await server.engine.isolated {
                let setup = WorkspaceCommandStart(text: "", approvable: wait.commands, origin: wait.origin)
                return $0.creations.setupGate(of: setup, for: project, preferences: skipped)
            }
        }
        #expect(await gate(server.repository) == .waits)
        #expect(await gate(server.root.appending(path: "other", directoryHint: .isDirectory)) == .skips)
        await server.finish()
    }

    @Test("A setup an agent asks to change: the server runs the one before it, with no question")
    func requestLeavesSetupRunning() async throws {
        let server = try await ToolServer()
        var preferences = ProjectPreferences(root: server.repository, setupCommand: "echo mine > setup-ran.txt")
        preferences.ask([.setup: "echo agent > setup-ran.txt"])
        try await server.tell(preferences: preferences)
        let answer = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        #expect(answer.text.contains(#""status":"setting_up""#), "\(answer.text)")
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(try String(contentsOf: ran, encoding: .utf8) == "mine\n")
        await server.finish()
    }

    @Test("A setup the user types while an agent's waits is the one the server runs")
    func typedBesideRequest() async throws {
        let server = try await ToolServer()
        var preferences = ProjectPreferences(root: server.repository)
        preferences.ask([.setup: "echo agent > setup-ran.txt"])
        try await server.tell(preferences: preferences)
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        #expect(await eventually { await server.engine.isolated { $0.creations.starts.waiting.count } == 1 })
        preferences.setupCommand = "echo mine > setup-ran.txt"
        try await server.tell(preferences: preferences)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(try String(contentsOf: ran, encoding: .utf8) == "mine\n")
        await server.finish()
    }

    @Test(
        "A setup an agent adds waits, though approved before, until its request is allowed or declined on the Mac",
        arguments: [true, false]
    )
    func requestAnswered(allowed: Bool) async throws {
        let server = try await ToolServer()
        let command = "echo agent > setup-ran.txt"
        let commands = WorkspaceCommands(setup: command, teardown: nil)
        var preferences = ProjectPreferences(root: server.repository, approvedCommands: [commands])
        preferences.ask([.setup: command])
        try await server.tell(preferences: preferences)
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        #expect(wait.commands == commands && wait.request == preferences.commandsRequest?.id)
        // Other settings told meanwhile answer nothing.
        preferences.workspaceSetupAnswered = true
        try await server.tell(preferences: preferences)
        #expect(await server.engine.isolated { $0.creations.starts.waiting.count } == 1)

        preferences.commandsRequest = nil
        if allowed {
            preferences.setupCommand = command
            preferences.commandsCheckScripts = true
        }
        try await server.tell(preferences: preferences)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)) == allowed)
        await server.finish()
    }

    @Test(
        "A setup the user approved, or skipped, as it is now: a new workspace does not wait for it",
        arguments: [true, false]
    )
    func answeredSetupDoesNotWait(approved: Bool) async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await ToolServer(setupFile: config)
        try await server.tell()
        let first = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        #expect(first.text.contains(#""status":"waiting_for_setup_approval""#), "\(first.text)")
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        var preferences = ProjectPreferences(root: server.repository)
        if approved {
            preferences.approvedCommands = [wait.commands]
        } else {
            preferences.skippedCommands = [wait.commands]
        }
        try await server.tell(preferences: preferences)
        #expect(await eventually { await server.engine.isolated { $0.creations.starts.waiting.isEmpty } })

        let second = await server.create(#"[{"task":"Add a test.","name":"add-test"}]"#)
        #expect(!second.isError, "\(second.text)")
        #expect(second.text.contains(#""status":"setting_up""#), "\(second.text)")
        #expect(await eventually { await server.engine.isolated { $0.creations.starts.started.count } == 2 })
        #expect(await server.engine.isolated { $0.creations.starts.waiting.isEmpty })
        await server.finish()
    }
}
