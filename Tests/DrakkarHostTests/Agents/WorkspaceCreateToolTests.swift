import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// What `read` comes to give within the looks of ``eventually(looks:every:_:)``, `nil` when it gives nothing.
private func eventuallyRead<Value>(_ read: () async -> Value?) async -> Value? {
    var found: Value?
    _ = await eventually {
        found = await read()
        return found != nil
    }
    return found
}

/// Terminals of a server that run each program in a session of their own, kept so a test sees what started.
private final class SessionTerminals: HostTerminals {
    let opened = Mutex<[TerminalOpenParams]>([])

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        let count = opened.withLock { opened in
            opened.append(params)
            return opened.count
        }
        return .session(TerminalSessionID(rawValue: "session-\(count)"))
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}
    func close(_ session: TerminalSessionID) async throws(HostError) {}
    func list() async -> [TerminalSessionInfo] { [] }
    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}

/// `create_workspaces` of a server's agent: the engine makes each child workspace, runs its setup as the Mac allowed it
/// and starts the child's agent itself, with no Mac; a setup the user has not approved waits for the Mac's answer.
@Suite("Workspaces a server's agent creates")
struct WorkspaceCreateToolTests {
    /// A server with Claude Code installed and a project of one repository laid out, its main checkout's agent placed.
    private struct Server {
        let root: URL
        let repository: URL
        let engine: HostEngine
        let terminals = SessionTerminals()
        let client: HostClient

        init(setupFile: String? = nil) async throws {
            root = try LocalDisk().makeFolder(named: "drakkar-create-tool")
            repository = root.appending(path: "shop", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
            try Data("shop\n".utf8).write(to: repository.appending(path: "README.md"))
            var files = ["README.md"]
            if let setupFile {
                let folder = repository.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(setupFile.utf8).write(to: folder.appending(path: "workspace.json"))
                files.append(".drakkar/workspace/workspace.json")
            }
            for line in [["init", "-q", "-b", "main"], ["add"] + files, ["commit", "-qm", "First"]] {
                let ran = try await runToEnd(
                    [
                        "/usr/bin/env", "git", "-C", repository.path(percentEncoded: false), "-c", "user.name=t", "-c",
                        "user.email=t@t",
                    ] + line
                )
                #expect(ran.status == 0, "\(ran.errors)")
            }
            let platform = RecordingPlatform(terminals: terminals)
            let setup = ClaudeSetup(
                folders: ClaudeSetupFolders(
                    root: root.appending(path: "claude", directoryHint: .isDirectory),
                    secrets: root.appending(path: "secrets", directoryHint: .isDirectory),
                    home: root.path(percentEncoded: false),
                    machine: "m1"
                ),
                platform: platform,
                hostEnvironment: [:]
            )
            let platformName = try #require(setup.installer.platformName)
            let program = setup.folders.root.appending(path: "versions/2.1.319/\(platformName)/claude")
            try FileManager.default.createDirectory(
                at: program.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            _ = FileManager.default.createFile(
                atPath: program.path(percentEncoded: false),
                contents: Data("#!/bin/sh\n".utf8),
                attributes: [.posixPermissions: 0o755]
            )
            engine = HostEngine(
                identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
                platform: platform,
                storage: .inMemory,
                claude: setup.folders.claudeFolders,
                agents: AgentRegistry([ClaudeAgent.profile]),
                claudeSetup: setup
            )
            await engine.useAgentFiles(
                AgentLaunchFiles(
                    hookURL: "http://127.0.0.1:4100/hook",
                    token: "secret-token",
                    settings: root.appending(path: "support/claude-hooks.json"),
                    mcpConfig: nil
                )
            )
            client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .mac, id: "create", name: "Create"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await engine.connectInMemory())
            _ = try await HostWorkspaceMaker(client: client).layout(
                for: repository,
                root: root.appending(path: "workspaces", directoryHint: .isDirectory),
                legacyFolder: ".worktrees",
                isRepository: true
            )
            let project = repository.path(percentEncoded: false)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "main", workspace: AgentWorkspace(project: project, folder: project))
            )
        }

        /// Calls `create_workspaces` as the main checkout's agent does, through `/mcp`.
        func create(_ tasks: String) async -> (text: String, isError: Bool) {
            let body =
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_workspaces","#
                + #""arguments":{"tasks":\#(tasks)}}}"#
            let answer = await engine.receiveHook(
                HookRequest(route: .mcp, agent: .claude, agentID: "main", body: Array(body.utf8))
            )
            let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(answer.body))) ?? .null
            let result = json["result"]
            return (result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "", result?["isError"] == true)
        }

        /// Tells the engine the Mac's settings, as a client of the Mac does.
        func tell(canCreate: Bool = true, preferences: ProjectPreferences? = nil) async throws {
            _ = try await client.call(
                .agentSettings,
                MacAgentSettings(
                    canCreateWorkspaces: canCreate,
                    branchTypes: ["feature", "fix"],
                    projects: [preferences ?? ProjectPreferences(root: repository)]
                )
            )
        }

        func finish() async {
            await client.disconnect()
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static let task = #"[{"task":"Build the login form.","name":"Login form","backlog_task":1}]"#

    @Test("No workspace is made until the Mac told its settings, nor while they forbid it")
    func refusedUntilAllowed() async throws {
        let server = try await Server()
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
        let server = try await Server()
        try await server.tell()
        let backlog = HostBacklogStorage(client: server.client)
        let project = PathKey.normalized(server.repository)
        _ = try await server.client.call(
            .agentTool,
            AgentToolParams(agentID: "main", tool: BacklogMCPTools.backlogAdd, arguments: ["title": "Login"])
        )
        let answer = await server.create(Self.task)
        #expect(!answer.isError, "\(answer.text)")
        #expect(answer.text.contains(#""workspace":"login-form""#), "\(answer.text)")
        #expect(answer.text.contains(#""branch":"feature/login-form""#), "\(answer.text)")
        #expect(answer.text.contains(#""status":"setting_up""#), "\(answer.text)")
        #expect(answer.text.contains(WorkspaceCreationWords.reportsNote))
        let started = try #require(
            await eventuallyRead { await server.engine.childStarts.started.values.first }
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
        #expect(await eventually { await server.engine.childStarts.started.isEmpty })
        await server.finish()
    }

    @Test("A setup the user has not approved waits; the agent starts once the Mac tells it approved")
    func setupWaitsForTheMac() async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await Server(setupFile: config)
        try await server.tell()
        let answer = await server.create(#"[{"task":"Fix it.","name":"fix-it","type":"fix"}]"#)
        #expect(answer.text.contains(#""status":"waiting_for_setup_approval""#), "\(answer.text)")
        let wait = try #require(await eventuallyRead { await server.engine.childStarts.waiting.values.first?.wait })
        #expect(wait.commands.setup?.contains("echo ready") == true)
        #expect(await server.engine.childStarts.started.isEmpty)
        var preferences = ProjectPreferences(root: server.repository)
        preferences.approvedCommands = [wait.commands]
        try await server.tell(preferences: preferences)
        let started = try #require(await eventuallyRead { await server.engine.childStarts.started.values.first })
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        #expect(await server.engine.childStarts.waiting.isEmpty)
        await server.finish()
    }

    @Test("A setup the user skipped does not run, and the agent starts without it")
    func skippedSetup() async throws {
        let config = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await Server(setupFile: config)
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let wait = try #require(await eventuallyRead { await server.engine.childStarts.waiting.values.first?.wait })
        var preferences = ProjectPreferences(root: server.repository)
        preferences.skippedCommands = [wait.commands]
        try await server.tell(preferences: preferences)
        let started = try #require(await eventuallyRead { await server.engine.childStarts.started.values.first })
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(!FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        await server.finish()
    }
}
