import DrakkarModel
import DrakkarProtocol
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

        init() throws {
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
        }

        func client() async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .mac, id: "run", name: "Run"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await engine.connectInMemory())
            return client
        }

        var files: AgentLaunchFiles {
            AgentLaunchFiles(
                hookURL: "http://127.0.0.1:4100/hook",
                token: "secret-token",
                settings: root.appending(path: "support/claude-hooks.json"),
                mcpConfig: root.appending(path: "support/claude-mcp.json")
            )
        }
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

        await server.engine.useAgentFiles(server.files)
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
        await client.disconnect()
    }

    @Test("A resume of a session a move laid in its workspace's folder of sessions names that folder")
    func resumeOfMovedSession() async throws {
        let server = try Server()
        defer { try? FileManager.default.removeItem(at: server.root) }
        await server.engine.useAgentFiles(server.files)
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
        _ = try await client.connect(over: await host.connect())
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            _ = try await client.call(.agentRun, Self.params(.new(sessionID: Self.session)))
        }
        await client.disconnect()
    }
}
