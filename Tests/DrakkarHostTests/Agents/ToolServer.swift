import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// Terminals of a server that run each program in a session of their own, kept so a test sees what started.
final class ServerSessionTerminals: HostTerminals {
    let opened = Mutex<[TerminalOpenParams]>([])
    let closed = Mutex<[TerminalSessionID]>([])
    let beforeRefusal = Mutex<(@Sendable () async -> Void)?>(nil)

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        if let wait = beforeRefusal.withLock({ $0 }) {
            await wait()
            throw .internal
        }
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
    func close(_ session: TerminalSessionID) async throws(HostError) { closed.withLock { $0.append(session) } }

    func list() async -> [TerminalSessionInfo] {
        let gone = closed.withLock { $0 }
        return opened.withLock { $0.indices }.map { TerminalSessionID(rawValue: "session-\($0 + 1)") }
            .filter { !gone.contains($0) }
            .map { TerminalSessionInfo(sessionId: $0, startedAt: Timestamp(rawValue: 0)) }
    }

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

/// A server with Claude Code installed and a project of one repository laid out, its main checkout's agent placed, for
/// the tests of the tools the engine answers its agents.
struct ToolServer {
    let root: URL
    let repository: URL
    let engine: HostEngine
    let terminals = ServerSessionTerminals()
    let client: HostClient
    /// What a restarted engine of the same machine is made of.
    private let platform: RecordingPlatform
    private let setup: ClaudeSetup
    /// The engine's data folder, `nil` for one that keeps its state in memory.
    let dataFolder: URL?
    /// What the machine is and keeps besides its projects.
    private let machine: Machine

    /// What a machine is and keeps besides its projects.
    private struct Machine {
        /// What it is: a server unless told otherwise.
        var role: HostEngine.Role
        /// The copy of the Mac's connections its engine keeps, `nil` for an empty one.
        var connections: ConnectionStore?
        /// Its own connections, in place of a copy of the Mac's.
        var book: (any ConnectionsBook & ConnectionsBookEdits)?
        var automations: AutomationRunnerParts
        /// Reads its projects' workspace settings for its engine's maker in place of the disk, `nil` for the disk.
        var settingsFiles: (any WorkspaceSettingsReading)?
        var otherAgents: @Sendable (ClaudeSetup) -> [any HostAgentAdapter]
        var devices: DeviceParts
    }

    /// Makes the server.
    ///
    /// - Parameters:
    ///   - setupFile: The project's `.drakkar/workspace/workspace.json`, committed; none without.
    ///   - ignored: The lines of the project's `.gitignore`, committed; none without.
    ///   - keepsState: True for an engine that keeps its state in a data folder, as a server's daemon does.
    ///   - projects: The repositories of a folder of several, each with its `.drakkar/workspace/workspace.json` when
    ///     given: `shop` is then that folder, no repository itself, and `setupFile` and `ignored` are left out.
    ///   - connections: The copy of the Mac's connections the engine keeps; an empty one without.
    ///   - role: What the machine is.
    ///   - book: The machine's own connections, in place of `connections`.
    ///   - automations: The machine's automations; none yet by default.
    ///   - settingsFiles: Reads the projects' workspace settings for the engine's maker in place of the disk, such as a
    ///     test's gate over it.
    ///   - otherAgents: The adapters the machine holds besides Claude Code's, over its setup.
    ///   - devices: The devices a server trusts; none by default.
    /// - Throws: What making its folders, its repository or its engine's layout threw.
    init(
        setupFile: String? = nil,
        ignored: [String] = [],
        keepsState: Bool = false,
        projects: [String: String?] = [:],
        connections: ConnectionStore? = nil,
        role: HostEngine.Role = .server,
        book: (any ConnectionsBook & ConnectionsBookEdits)? = nil,
        automations: AutomationRunnerParts = .idle(),
        settingsFiles: (any WorkspaceSettingsReading)? = nil,
        otherAgents: @escaping @Sendable (ClaudeSetup) -> [any HostAgentAdapter] = { _ in [] },
        devices: DeviceParts = .none
    ) async throws {
        let machine = Machine(
            role: role,
            connections: connections,
            book: book,
            automations: automations,
            settingsFiles: settingsFiles,
            otherAgents: otherAgents,
            devices: devices
        )
        self.machine = machine
        root = try LocalDisk().makeFolder(named: "drakkar-create-tool")
        dataFolder = keepsState ? root.appending(path: "data", directoryHint: .isDirectory) : nil
        if let dataFolder { try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true) }
        repository = root.appending(path: "shop", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        for (name, setup) in projects.sorted(by: { $0.key < $1.key }) {
            try await Self.makeRepository(
                repository.appending(path: name, directoryHint: .isDirectory),
                setupFile: setup
            )
        }
        if projects.isEmpty { try await Self.makeRepository(repository, setupFile: setupFile, ignored: ignored) }
        let platform = RecordingPlatform(terminals: terminals)
        self.platform = platform
        let setup = ClaudeSetup(
            folders: ClaudeSetupFolders(
                AgentSetupFolders(
                    root: root.appending(path: "claude", directoryHint: .isDirectory),
                    secrets: root.appending(path: "secrets", directoryHint: .isDirectory),
                    home: root.path(percentEncoded: false),
                    machine: "m1"
                )
            ),
            platform: platform,
            hostEnvironment: [:]
        )
        let platformName = try #require(setup.installer.platformName)
        let program = setup.folders.root.appending(path: "versions/2.1.319/\(platformName)/claude")
        try ProcessStarts.writeProgram("#!/bin/sh\n", to: program)
        self.setup = setup
        engine = Self.engine(platform: platform, setup: setup, dataFolder: dataFolder, machine: machine)
        await engine.useAgentFiles(
            .claude(
                hookURL: "http://127.0.0.1:4100/hook",
                token: "secret-token",
                settings: root.appending(path: "support/claude-hooks.json"),
                mcpConfig: nil
            ),
            for: .claude
        )
        client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "create", name: "Create"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory())
        let workspaces = root.appending(path: "workspaces", directoryHint: .isDirectory)
        let maker = HostWorkspaceMaker(client: client)
        _ = try await maker.layout(
            for: repository,
            root: workspaces,
            inRepositoryFolder: ".worktrees",
            isRepository: projects.isEmpty
        )
        // A folder's window lays out each of its projects too.
        for name in projects.keys {
            let project = repository.appending(path: name, directoryHint: .isDirectory)
            _ = try await maker.layout(
                for: project,
                root: workspaces,
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
        }
        let project = repository.path(percentEncoded: false)
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(agentID: "main", workspace: AgentWorkspace(project: project, folder: project))
        )
    }

    /// Makes a repository at `folder` with one commit of a README, `.gitignore` and the workspace settings given.
    private static func makeRepository(_ folder: URL, setupFile: String?, ignored: [String] = []) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("shop\n".utf8).write(to: folder.appending(path: "README.md"))
        var files = ["README.md"]
        if !ignored.isEmpty {
            try Data((ignored.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: ".gitignore"))
            files.append(".gitignore")
        }
        if let setupFile {
            let settings = folder.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
            try Data(setupFile.utf8).write(to: settings.appending(path: "workspace.json"))
            files.append(".drakkar/workspace/workspace.json")
        }
        for line in [["init", "-q", "-b", "main"], ["add"] + files, ["commit", "-qm", "First"]] {
            let ran = try await runToEnd(
                [
                    "/usr/bin/env", "git", "-C", folder.path(percentEncoded: false), "-c", "user.name=t", "-c",
                    "user.email=t@t",
                ] + line
            )
            #expect(ran.status == 0, "\(ran.errors)")
        }
    }

    /// A new engine of the machine, as a daemon that starts again makes: with the same data folder.
    func restartedEngine() -> HostEngine {
        Self.engine(platform: platform, setup: setup, dataFolder: dataFolder, machine: machine)
    }

    private static func engine(
        platform: RecordingPlatform,
        setup: ClaudeSetup,
        dataFolder: URL?,
        machine: Machine
    ) -> HostEngine {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build")
        let storage = dataFolder.map { HostStorage.inFolder($0, log: platform.log) } ?? .inMemory
        let adapters = HostAgentAdapters([ClaudeHostAdapter(setup: setup)] + machine.otherAgents(setup))
        let seams = HostEngine.TestSeams(
            settingsFiles: machine.settingsFiles,
            connectionsCopy: machine.role == .server ? machine.book : nil
        )
        assert(machine.connections == nil || machine.role == .server, "Only a server keeps a copy of the connections")
        let engine =
            switch machine.role {
            case .userMac:
                HostEngine.userMacForTests(
                    identity: identity,
                    platform: platform,
                    storage: storage,
                    adapters: adapters,
                    connections: machine.book ?? MemoryConnectionsBook(),
                    automations: machine.automations,
                    seams: seams
                )
            case .server:
                HostEngine.serverForTests(
                    identity: identity,
                    platform: platform,
                    storage: storage,
                    adapters: adapters,
                    connections: machine.connections ?? ConnectionStore(folder: nil, log: DrakkarLog.silent),
                    automations: machine.automations,
                    devices: machine.devices,
                    seams: seams
                )
            case .scheduler:
                HostEngine.schedulerForTests(
                    identity: identity,
                    platform: platform,
                    adapters: adapters,
                    seams: seams
                )
            }
        EngineWindow.open(on: engine)
        return engine
    }

    /// Calls `create_workspaces` as the main checkout's agent does, through `/mcp`.
    func create(_ tasks: String) async -> (text: String, isError: Bool) {
        await call("create_workspaces", #"{"tasks":\#(tasks)}"#)
    }

    /// Calls Drakkar's tool `tool` as the agent of the pane `agentID` does, through `/mcp`.
    func call(_ tool: String, _ arguments: String = "{}", as agentID: String = "main") async -> (
        text: String, isError: Bool
    ) {
        let body =
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
        let answer = await engine.receiveHook(
            HookRequest(route: .mcp, agent: .claude, agentID: agentID, body: Array(body.utf8))
        )
        let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(answer.body))) ?? .null
        let result = json["result"]
        return (result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "", result?["isError"] == true)
    }

    /// Tells the engine the Mac's settings, as a client of the Mac does.
    func tell(
        canCreate: Bool = true,
        preferences: ProjectPreferences? = nil,
        also: [ProjectPreferences] = [],
        mainAgent: AgentKind? = nil,
        branch: BranchChoice? = nil
    ) async throws {
        _ = try await client.call(
            .agentSettings,
            MacAgentSettings(
                canCreateWorkspaces: canCreate,
                branchTypes: ["feature", "fix"],
                projects: [preferences ?? ProjectPreferences(root: repository)] + also,
                mainAgent: mainAgent,
                deletedWorkspaceBranch: branch
            )
        )
    }

    func finish() async {
        await client.disconnect()
        try? FileManager.default.removeItem(at: root)
    }
}
