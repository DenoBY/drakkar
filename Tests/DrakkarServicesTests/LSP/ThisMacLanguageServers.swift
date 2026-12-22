import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation

@testable import DrakkarServices

/// This Mac's host as the app makes it for language servers: the engine in this process with the app's runner, its
/// servers found in the test's `PATH` and home, reached over `lsp.*` in memory.
final class ThisMacLanguageServers: Sendable {
    let engine: HostEngine

    /// - Parameters:
    ///   - home: The home the host gives servers, `${HOME}`.
    ///   - cacheFolder: The folder of their indexes.
    ///   - environment: The environment the host's programs get, whose `PATH` it searches.
    init(home: String, cacheFolder: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let platform = DarwinPlatform(
            processes: SystemProcessRunner(),
            trash: { _ in throw CocoaError(.featureUnsupported) }
        )
        engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test"),
            platform: platform,
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: ClaudeFolders(root: URL(filePath: home).appending(path: "no-claude")))],
                registry: AgentRegistry([])
            ),
            languageServers: LanguageServerSetup(
                home: home,
                cacheFolder: cacheFolder,
                environment: { environment },
                runtimePaths: LanguageServerSetup.macRuntimePaths,
                kegOnlyRoots: LanguageServerSetup.macKegOnlyRoots,
                processId: ProcessInfo.processInfo.processIdentifier
            )
        )
    }

    /// A new connection's language servers and files: what a pool of the app gets.
    func connect() async throws -> (machine: HostLanguageServers, files: HostProjectFiles) {
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        return (HostLanguageServers(client: client), HostProjectFiles(client: client))
    }
}

extension LanguageServerPool {
    /// A pool of `repositoryRoot` whose servers run on `host`, over a connection of its own.
    static func onThisMac(
        _ host: ThisMacLanguageServers,
        repositoryRoot: String,
        locator: LanguageServerLocator
    ) async throws -> LanguageServerPool {
        let (machine, files) = try await host.connect()
        return LanguageServerPool(repositoryRoot: repositoryRoot, locator: locator, machine: machine, files: files)
    }
}
