import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `agent.run`: a server's host launches its agent with its own Claude Code, the files of its hook port, the project's
/// folders and an environment of its own; a host that launches none refuses.
@Suite("Agents a host launches itself")
struct AgentRunTests {
    private static let workspace = AgentWorkspace(
        project: "/home/dev/sundial",
        folder: "/home/dev/sundial-ws/ring-buffer",
        id: "6D3B7C1E-0000-4000-8000-000000000001",
        addedFolders: ["/home/dev/docs"]
    )

    /// An engine of a server with Claude Code installed in `root`, its versions under `claude/`.
    private struct Server {
        let root: URL
        let engine: HostEngine
        let setup: ClaudeSetup
        let program: URL

        /// - Parameter otherKind: Whether the host also holds Claude Code's adapter as an agent of another kind.
        /// - Throws: When the folder or the fake program can't be made.
        init(otherKind: Bool = false) throws {
            root = try LocalDisk().makeFolder(named: "drakkar-agent-run")
            let platform = RecordingPlatform()
            setup = ClaudeSetup(
                folders: ClaudeSetupFolders(
                    root: root.appending(path: "claude", directoryHint: .isDirectory),
                    secrets: root.appending(path: "secrets", directoryHint: .isDirectory),
                    home: "/home/dev",
                    machine: "m1"
                ),
                platform: platform,
                hostEnvironment: ["HTTPS_PROXY": "http://proxy:3128", "LANG": "en_US.UTF-8"]
            )
            let platformName = try #require(setup.installer.platformName)
            program = setup.folders.root.appending(path: "versions/2.1.319/\(platformName)/claude")
            try ProcessStarts.writeProgram("#!/bin/sh\n", to: program)
            engine = HostEngine.serverForTests(
                identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
                platform: platform,
                storage: .inMemory,
                adapters: HostAgentAdapters(
                    [ClaudeHostAdapter(setup: setup)]
                        + (otherKind ? [OtherKindAdapter(base: ClaudeHostAdapter(setup: setup))] : [])
                )
            )
        }

        func client() async throws -> HostClient {
            try await connected().client
        }

        /// A client connected to the engine, and the engine's answer to its handshake.
        func connected() async throws -> (client: HostClient, handshake: InitializeResult) {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .mac, id: "run", name: "Run"),
                    requiresExactBuild: true
                )
            )
            let handshake = try await client.connect(over: await engine.connectInMemory())
            return (client, handshake)
        }

        var files: AgentLaunchFiles {
            AgentLaunchFiles(
                hookURL: "http://127.0.0.1:4100/hook",
                token: "secret-token",
                settings: root.appending(path: "support/claude-hooks.json"),
                mcpConfig: root.appending(path: "support/claude-mcp.json"),
                cleanSettings: root.appending(path: "support/claude-hooks-clean.json")
            )
        }
    }

    /// Claude Code's adapter as an agent of another kind: one with a setup whose files the host does not write.
    private struct OtherKindAdapter: HostAgentAdapter {
        let base: ClaudeHostAdapter

        var agent: any AgentDefinition { OtherKindAgent() }
        var hookReader: any AgentHookReader.Type { base.hookReader }
        var alwaysWritable: [URL] { base.alwaysWritable }
        var setup: (any HostAgentSetup)? { base.setup }

        func copyProbe(on platform: any HostPlatform) -> any AgentCopyProbe { base.copyProbe(on: platform) }

        func sessions(on machine: AgentSessionsMachine) -> AgentSessions { base.sessions(on: machine) }

        func flowPluginRoot(in folder: URL) -> URL { base.flowPluginRoot(in: folder) }

        func writeAutomationSessionFiles(
            servers: [AgentMCPServer],
            automation: URL,
            model: String?,
            into folder: URL
        ) throws(AgentHeadlessRefusal) -> (folder: String, files: AgentSessionFiles) {
            try base.writeAutomationSessionFiles(servers: servers, automation: automation, model: model, into: folder)
        }

        func writeServerFiles(
            hookURL: String,
            token: String,
            in folders: ServerAgentFolders,
            env: [String: String]
        ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure]) {
            try base.writeServerFiles(hookURL: hookURL, token: token, in: folders, env: env)
        }
    }

    /// Claude Code as an agent of another kind.
    private struct OtherKindAgent: AgentDefinition {
        private let base = ClaudeAgent()

        var kind: AgentKind { .shell }
        var profile: AgentProfile { base.profile }
        var displayName: String { base.displayName }
        var productName: String { base.productName }
        var mark: String { base.mark }
        var installGuide: URL? { base.installGuide }
        var signInCommand: String { base.signInCommand }
        var instructionFiles: String { base.instructionFiles }
        var sessionVariables: SessionVariables { base.sessionVariables }
        var flowDialect: (any FlowDialect)? { base.flowDialect }
        var timings: AgentTimings { base.timings }

        func usage(statusLine body: Data) throws -> AgentUsage { try base.usage(statusLine: body) }

        func ownsVariable(_ name: String) -> Bool { base.ownsVariable(name) }

        func command(for request: AgentCommandRequest) -> AgentCommand { base.command(for: request) }
    }

    private static let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
    private static let moved = "7a1d2c3e-0000-4000-8000-000000000002"
    private static let other = "7a1d2c3e-0000-4000-8000-000000000003"

    private static func params(_ session: AgentSessionStart) -> AgentRunParams {
        AgentRunParams(
            agent: .claude,
            session: session,
            cwd: workspace.folder,
            environment: ["DRAKKAR_PORT_BASE": "41000"],
            size: TerminalSize(cols: 100, rows: 30),
            placement: AgentPlacement(agentID: "pane-1", workspace: workspace)
        )
    }

    @Test("Before its hooks listen the host refuses; then the agent runs its Claude Code with the host's files")
    func launch() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        let client = try await server.client()
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            _ = try await client.call(.agentRun, Self.params(.new(sessionID: Self.session)))
        }

        await server.engine.useAgentFiles(server.files, for: .claude)
        let launch = try await client.call(.agentRun, Self.params(.request(sessionID: Self.session, prompt: "Hello")))
        guard case .direct(let direct) = launch else {
            Issue.record("Not a direct launch: \(launch)")
            return
        }
        let support = server.root.appending(path: "support").path(percentEncoded: false)
        #expect(
            direct.command == [
                server.program.path(percentEncoded: false), "--session-id", Self.session, "--add-dir", "/home/dev/docs",
                "--mcp-config", support + "/claude-mcp.json", "--settings", support + "/claude-hooks.json", "--",
                "Hello",
            ]
        )
        #expect(direct.cwd == Self.workspace.folder)
        let environment = direct.environment
        #expect(environment["DRAKKAR_AGENT_ID"] == "pane-1")
        #expect(environment["DRAKKAR_TOKEN"] == "secret-token")
        #expect(environment["DRAKKAR_HOOK_URL"] == "http://127.0.0.1:4100/hook")
        #expect(environment["DRAKKAR_PORT_BASE"] == "41000")
        #expect(environment["CLAUDE_CONFIG_DIR"] == server.setup.folders.config.path(percentEncoded: false))
        #expect(environment["HTTPS_PROXY"] == "http://proxy:3128")
        #expect(environment["DISABLE_AUTOUPDATER"] == "1")
        #expect(environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == "1")
        // A new session lies where Claude Code names it after the folder.
        #expect(environment["CLAUDE_CODE_PROJECT_DIR_NAME"] == nil)
        #expect(server.engine.workspace(ofAgent: "pane-1") == Self.workspace)
        // A session id goes into the agent's argv and a path: one that is no UUID is refused before either.
        await #expect(throws: (any Error).self) {
            _ = try await client.call(.agentRun, Self.params(.resume(sessionID: "--dangerously-skip-permissions")))
        }
        var optionFolder = Self.params(.new(sessionID: Self.session))
        optionFolder.placement.workspace?.addedFolders = ["--dangerously-skip-permissions"]
        var relativeFolder = Self.params(.new(sessionID: Self.session))
        relativeFolder.cwd = "sundial"
        for refused in [optionFolder, relativeFolder] {
            await #expect(throws: (any Error).self) { _ = try await client.call(.agentRun, refused) }
        }
        await client.disconnect()
    }

    @Test(
        "The proxy the client gave reaches the agents only in their settings files, 0600, written again as it changes"
    )
    func proxyInSettings() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        let support = server.root.appending(path: "support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let user = ClaudeFolders(root: server.root.appending(path: "user", directoryHint: .isDirectory))
        try await server.engine.useAgentFiles(
            for: .claude,
            writing: { env throws(AgentFileFailure) in
                let written = try ClaudeAgentSupport.write(
                    hookURL: "http://127.0.0.1:4100/hook",
                    in: support,
                    user: user,
                    env: env
                )
                return AgentLaunchFiles(
                    hookURL: "http://127.0.0.1:4100/hook",
                    token: "secret-token",
                    settings: written.settings,
                    mcpConfig: written.mcpConfig,
                    cleanSettings: written.cleanSettings
                )
            }
        )
        let client = try await server.client()
        struct Started {
            var environment: [String: String]
            // `env` of the settings file and of the clean one.
            var settings: JSONValue?
            var clean: JSONValue?
        }
        func launch() async throws -> Started {
            let reply = try await client.call(.agentRun, Self.params(.new(sessionID: Self.session)))
            guard case .direct(let direct) = reply else { throw HostError.internal }
            let command = try #require(direct.command)
            let index = try #require(command.firstIndex(of: "--settings"))
            let settings = URL(filePath: command[index + 1])
            #expect(settings == support.appending(path: HookSettings.fileName))
            func env(_ file: URL) throws -> JSONValue? {
                try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))["env"]
            }
            return Started(
                environment: direct.environment,
                settings: try env(settings),
                clean: try env(support.appending(path: HookSettings.cleanFileName))
            )
        }

        // None given: the host's own proxy in the environment, as a shell of the server has it; the settings keep
        // loopback out of any proxy, a project's too.
        var started = try await launch()
        #expect(started.environment["HTTPS_PROXY"] == "http://proxy:3128")
        let loopback: JSONValue = ["NO_PROXY": "127.0.0.1,localhost", "no_proxy": "127.0.0.1,localhost"]
        #expect(started.settings == loopback && started.clean == loopback)

        let given = AgentProxy(address: "http://p.example:3128", user: "u", password: "s3cret", bypass: "corp")
        try await server.setup.setProxy(given)
        started = try await launch()
        let carried = JSONValue.object(given.variables.mapValues(JSONValue.string))
        #expect(started.settings == carried && started.clean == carried)
        #expect(started.settings?["NO_PROXY"] == "corp,127.0.0.1,localhost")
        for name in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"] {
            #expect(started.environment[name] == nil, "\(name)")
        }
        #expect(started.environment["NO_PROXY"] == "127.0.0.1,localhost")
        for name in [HookSettings.fileName, HookSettings.cleanFileName] {
            let path = support.appending(path: name).path(percentEncoded: false)
            #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        }

        try await server.setup.setProxy(nil)
        started = try await launch()
        #expect(started.settings == loopback && started.clean == loopback)
        #expect(started.environment["HTTPS_PROXY"] == "http://proxy:3128")
        await client.disconnect()
    }

    @Test("A resume of a session a move laid in its workspace's folder of sessions names that folder")
    func resumeOfMovedSession() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        await server.engine.useAgentFiles(server.files, for: .claude)
        let client = try await server.client()
        let id = try #require(Self.workspace.id.flatMap(UUID.init(uuidString:)))
        let folder = server.setup.folders.config.appending(path: "projects/\(ProjectFolderName.workspace(id))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcript = folder.appending(path: Self.moved + ".jsonl").path(percentEncoded: false)
        _ = FileManager.default.createFile(atPath: transcript, contents: nil)

        for (session, named) in [(Self.moved, true), (Self.other, false)] {
            guard case .direct(let direct) = try await client.call(.agentRun, Self.params(.resume(sessionID: session)))
            else {
                Issue.record("Not a direct launch")
                return
            }
            #expect(direct.command?.contains("--resume") == true)
            let expected = named ? ProjectFolderName.workspace(id) : nil
            #expect(direct.environment["CLAUDE_CODE_PROJECT_DIR_NAME"] == expected, "\(session)")
        }
        await client.disconnect()
    }

    @Test("Scratch's agent starts clean in the host's Scratch folder, which the host makes and tells, and lists there")
    func scratch() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        await server.engine.useAgentFiles(server.files, for: .claude)
        let (client, handshake) = try await server.connected()
        let scratch = server.setup.folders.scratch
        #expect(scratch == server.root.appending(path: "scratch", directoryHint: .isDirectory))
        #expect(handshake.scratch == scratch.path(percentEncoded: false))
        #expect(!FileManager.default.fileExists(atPath: scratch.path(percentEncoded: false)))

        let params = AgentRunParams(
            agent: .claude,
            session: .new(sessionID: Self.session),
            cwd: try #require(handshake.scratch),
            environment: [:],
            size: TerminalSize(cols: 100, rows: 30),
            placement: AgentPlacement(agentID: "pane-scratch", workspace: nil),
            profile: .clean(permissionMode: .acceptEdits)
        )
        guard case .direct(let direct) = try await client.call(.agentRun, params) else {
            Issue.record("Not a direct launch")
            return
        }
        let support = server.root.appending(path: "support").path(percentEncoded: false)
        #expect(
            direct.command == [
                server.program.path(percentEncoded: false), "--session-id", Self.session, "--permission-mode",
                "acceptEdits", "--mcp-config", support + "/claude-mcp.json", "--allowedTools", "mcp__drakkar",
                "--settings", support + "/claude-hooks-clean.json",
            ]
        )
        #expect(direct.cwd == handshake.scratch)
        #expect(direct.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == nil)
        #expect(direct.environment["CLAUDE_CODE_PROJECT_DIR_NAME"] == nil)
        #expect(direct.environment["DRAKKAR_AGENT_ID"] == "pane-scratch")
        #expect((try? scratch.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true)
        #expect(server.engine.workspace(ofAgent: "pane-scratch") == nil)

        // Its sessions lie where Claude Code names them after the folder, and the window lists them there.
        // Claude Code names it after the real path, `/private/var` where the path says `/var`.
        let real = try #require(PathKey.realIfPresent(scratch))
        let folder = server.setup.folders.config.appending(
            path: "projects/\(ProjectFolderName.encode(real))",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line =
            #"{"type":"user","uuid":"u1","timestamp":"2026-11-12T10:00:00.000Z","cwd":"\#(real)","#
            + #""sessionId":"\#(Self.session)","message":{"role":"user","content":"Hello"}}"# + "\n"
        try Data(line.utf8).write(to: folder.appending(path: "\(Self.session).jsonl"))
        let listed = await HostSessionStore(client: client).sessions(in: [scratch])
        #expect(listed.map(\.id) == [Self.session])

        // A clean start allows Drakkar's tools without asking: never in a workspace.
        var placed = params
        placed.placement = AgentPlacement(agentID: "pane-scratch", workspace: Self.workspace)
        await #expect(throws: (any Error).self) { _ = try await client.call(.agentRun, placed) }

        // Without the settings of a clean start the host would give the regular ones: it refuses.
        var files = server.files
        files.cleanSettings = nil
        await server.engine.useAgentFiles(files, for: .claude)
        await #expect(throws: HostError.internal) { _ = try await client.call(.agentRun, params) }
        await client.disconnect()
    }

    @Test("A terminal opened in the Scratch folder makes it for its owner alone; one elsewhere makes no folder")
    func terminalMakesScratchFolder() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        let (client, handshake) = try await server.connected()
        let scratch = try #require(handshake.scratch)
        let elsewhere = server.root.appending(path: "elsewhere").path(percentEncoded: false)
        let size = TerminalSize(cols: 100, rows: 30)

        _ = try await client.call(
            .terminalOpen,
            TerminalOpenParams(cwd: elsewhere, command: nil, environment: [:], size: size)
        )
        #expect(!FileManager.default.fileExists(atPath: elsewhere))
        #expect(!FileManager.default.fileExists(atPath: scratch))

        _ = try await client.call(
            .terminalOpen,
            TerminalOpenParams(cwd: scratch, command: nil, environment: [:], size: size)
        )
        let attributes = try FileManager.default.attributesOfItem(atPath: scratch)
        #expect(attributes[.type] as? FileAttributeType == .typeDirectory)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        await client.disconnect()
    }

    @Test("Scratch's tools go to a pane whose agent's terminal was made, until the pane is gone")
    func scratchToolsFollowThePane() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        await server.engine.useAgentFiles(server.files, for: .claude)
        let (client, handshake) = try await server.connected()
        func params(_ agentID: String) throws -> AgentRunParams {
            AgentRunParams(
                agent: .claude,
                session: .new(sessionID: Self.session),
                cwd: try #require(handshake.scratch),
                environment: [:],
                size: TerminalSize(cols: 100, rows: 30),
                placement: AgentPlacement(agentID: agentID, workspace: nil),
                profile: .clean(permissionMode: .acceptEdits)
            )
        }
        let scratch = server.setup.folders.scratch
        let blocker = scratch.deletingLastPathComponent()
            .appending(path: scratch.lastPathComponent, directoryHint: .notDirectory)
        #expect(FileManager.default.createFile(atPath: blocker.path(percentEncoded: false), contents: nil))
        await #expect(throws: HostError.internal) { _ = try await client.call(.agentRun, try params("pane-broken")) }
        let scratchPanes = { await server.engine.isolated { Set($0.turns.scratchFolders.keys) } }
        #expect(await !scratchPanes().contains("pane-broken"))

        try FileManager.default.removeItem(at: blocker)
        _ = try await client.call(.agentRun, try params("pane-scratch"))
        #expect(await scratchPanes().contains("pane-scratch"))
        await server.engine.agentGone("pane-scratch")
        #expect(await !scratchPanes().contains("pane-scratch"))
        await client.disconnect()
    }

    @Test("Only the default agent, whose files the host writes, launches: another kind with a setup is refused")
    func otherKindRefused() async throws {
        let server = try Server(otherKind: true)
        defer { try? FileManager.default.removeItem(at: server.root) }
        await server.engine.useAgentFiles(server.files, for: .claude)
        let client = try await server.client()
        var params = Self.params(.new(sessionID: Self.session))
        params.agent = .shell
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            _ = try await client.call(.agentRun, params)
        }
        params.agent = .claude
        guard case .direct = try await client.call(.agentRun, params) else {
            Issue.record("Not a direct launch")
            return
        }
        await client.disconnect()
    }

    @Test("This Mac's host launches no agent of its own")
    func refusedOnThisMac() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "run", name: "Run"),
                requiresExactBuild: true
            )
        )
        let handshake = try await client.connect(over: await host.connect())
        #expect(handshake.scratch == nil)
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            _ = try await client.call(.agentRun, Self.params(.new(sessionID: Self.session)))
        }
        await client.disconnect()
    }
}
