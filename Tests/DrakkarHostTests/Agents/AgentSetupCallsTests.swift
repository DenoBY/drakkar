import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `agentSetup.*` goes to the setup of the agent the call names, and `claude.*` is the same group under its other
/// name; a host without the agent's setup does not know the methods.
@Suite("Calls that set up a server's agent")
struct AgentSetupCallsTests {
    private static func engine(root: URL, setup: Bool) throws -> (HostEngine, version: ClaudeVersion) {
        let platform = RecordingPlatform()
        let claude = ClaudeSetup(
            folders: ClaudeSetupFolders(
                root: root.appending(path: "claude", directoryHint: .isDirectory),
                secrets: root.appending(path: "secrets", directoryHint: .isDirectory),
                home: "/home/dev",
                machine: "m1"
            ),
            platform: platform,
            hostEnvironment: [:]
        )
        let version = try #require(ClaudeVersion("2.1.319"))
        let platformName = try #require(claude.installer.platformName)
        try ProcessStarts.writeProgram(
            "#!/bin/sh\n",
            to: claude.folders.root.appending(path: "versions/\(version)/\(platformName)/claude")
        )
        let adapter =
            setup
            ? ClaudeHostAdapter(setup: claude) : ClaudeHostAdapter(folders: claude.folders.claudeFolders)
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build")
        let adapters = HostAgentAdapters([adapter])
        let engine =
            setup
            ? HostEngine.serverForTests(identity: identity, platform: platform, storage: .inMemory, adapters: adapters)
            : HostEngine.userMacForTests(identity: identity, platform: platform, storage: .inMemory, adapters: adapters)
        return (engine, version)
    }

    private static func client(of engine: HostEngine) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "setup", name: "Setup"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory())
        return client
    }

    @Test("Both names answer the agent's setup, and its failures name the agent")
    func bothNames() async throws {
        let root = try LocalDisk().makeFolder(named: "drakkar-agent-setup")
        defer { try? FileManager.default.removeItem(at: root) }
        let (engine, version) = try Self.engine(root: root, setup: true)
        let client = try await Self.client(of: engine)

        let setup = HostAgentSetupClient(client: client, kind: .claude)
        #expect(try await setup.status().installed == [version])
        await #expect(throws: HostError.agentSetup(.claude, .noSignIn)) {
            try await setup.submit("code", to: UUID())
        }

        let old = RPCMethod<AgentSetupCall, ClaudeSetupStatus>("claude.status", changesState: false)
        #expect(try await client.call(old, .status).installed == [version])
        let oldSubmit = RPCMethod<AgentSetupCall, Empty>("claude.auth.submitCode", changesState: false)
        await #expect(throws: HostError.agentSetup(.claude, .noSignIn)) {
            _ = try await client.call(oldSubmit, .authSubmitCode(id: UUID(), code: "code"))
        }
        let mismatched = RPCMethod<AgentSetupCall, ClaudeSetupStatus>("claude.auth.status", changesState: false)
        await #expect(throws: HostError.internal) { _ = try await client.call(mismatched, .status) }
    }

    @Test("An agent without a setup, or a host without any, does not know the methods")
    func withoutSetup() async throws {
        let root = try LocalDisk().makeFolder(named: "drakkar-agent-setup")
        defer { try? FileManager.default.removeItem(at: root) }
        let (serverEngine, _) = try Self.engine(root: root, setup: true)
        let server = try await Self.client(of: serverEngine)
        await #expect(throws: HostError.versionMismatch) {
            _ = try await HostAgentSetupClient(client: server, kind: .shell).status()
        }

        let (macEngine, _) = try Self.engine(root: root, setup: false)
        let mac = try await Self.client(of: macEngine)
        await #expect(throws: HostError.versionMismatch) {
            _ = try await HostAgentSetupClient(client: mac, kind: .claude).status()
        }
        await #expect(throws: HostError.versionMismatch) {
            _ = try await mac.call(
                RPCMethod<AgentSetupCall, ClaudeSetupStatus>("claude.status", changesState: false),
                .status
            )
        }
    }
}
