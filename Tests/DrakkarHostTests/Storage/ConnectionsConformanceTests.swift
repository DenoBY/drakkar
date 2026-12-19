import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `connection.*`: the copy of the Mac's connections a host keeps, their secrets in files only the user reads, every
/// host alike.
extension HostSuites.HostConformanceTests {
    /// Runs `body` with a host of `kind` that syncs connections, and the folder it keeps them in on its machine.
    private func withConnectionsHost(
        _ kind: HostKind,
        _ body: (any HostUnderTest, _ folder: String) async throws -> Void
    ) async throws {
        switch kind {
        case .inProcess:
            let data = try LocalDisk().makeFolder(named: "drakkar-connections")
            defer { try? FileManager.default.removeItem(at: data) }
            let folder = data.appending(path: ConnectionStore.folderName, directoryHint: .isDirectory)
            try await body(
                InProcessHost(role: .server, connections: ConnectionStore(folder: folder, log: DrakkarLog.silent)),
                folder.path
            )
        case .linuxStdio:
            try await kind.withFreshHost { host, _ in
                let fresh = try #require(host as? FreshLinuxHost)
                try await body(host, fresh.home.hostFolder + "/state/" + ConnectionStore.folderName)
            }
        }
    }

    private func connectionsClient(of host: any HostUnderTest) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "mac"),
                requiresExactBuild: true
            ),
            configuration: .linuxTests
        )
        try await client.connect(over: try await host.connect())
        return client
    }

    /// The modes of the folder and everything in it, by path inside it (`.` for the folder).
    private func modes(under folder: String, on host: any HostUnderTest, kind: HostKind) async throws
        -> [String: String]
    {
        if kind == .inProcess {
            let paths = ["."] + (FileManager.default.subpaths(atPath: folder) ?? []).map { "./" + $0 }
            var modes: [String: String] = [:]
            for path in paths {
                let attributes = try FileManager.default.attributesOfItem(atPath: folder + "/" + path)
                let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                modes[path] = String(mode, radix: 8)
            }
            return modes
        }
        let script = "cd '\(folder)' && find . -exec stat -c '%a %n' {} \\;"
        let result = try await host.disk.run(["/bin/sh", "-c", script], in: URL(filePath: "/"))
        var modes: [String: String] = [:]
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            modes[String(parts[1])] = String(parts[0])
        }
        return modes
    }

    private static let logs = SyncedConnection(
        name: "logs",
        definition: .object(["name": "logs", "kind": "mcp", "server": .object(["command": "logs-server"])]),
        binding: .none
    )
    private static let landing = SyncedConnection(
        name: "primrose.landing",
        definition: .object(["name": "primrose.landing", "kind": "secret"]),
        binding: ConnectionBinding(projects: ["/srv/primrose"])
    )

    @Test(arguments: HostKind.allCases)
    func connectionsReachAHostAndItsChangesAndRemovalsFollow(kind: HostKind) async throws {
        try await withConnectionsHost(kind) { host, folder in
            let token = SecretKey(connection: "logs", name: "LOGS_TOKEN")
            let stripe = SecretKey(connection: "primrose.landing", name: "STRIPE_KEY")
            var source = ConnectionsSource(
                connections: [Self.logs, Self.landing],
                secrets: [token: "token-1", stripe: "sk_live_1\nsecond line"]
            )
            let connections = HostConnections(client: try await connectionsClient(of: host))
            let report = try await ConnectionsSync.bring(connections, to: source)
            #expect(report.put == ["logs", "primrose.landing"])
            #expect(report.secretsPut == [token, stripe])
            #expect(try await connections.list() == [Self.logs, Self.landing])
            let secrets = try await connections.secrets()
            #expect(secrets.map(\.key) == [token, stripe])
            #expect(secrets.allSatisfy { !$0.stamp.contains("token-1") && !$0.stamp.contains("sk_live") })
            // A sync with nothing new changes nothing.
            #expect(try await ConnectionsSync.bring(connections, to: source).isEmpty)

            // Only the user reads them: folders 0700, files 0600, the value in its file as it is.
            let modes = try await modes(under: folder, on: host, kind: kind)
            #expect(modes["."] == "700")
            #expect(modes["./secrets"] == "700")
            #expect(modes["./secrets/logs"] == "700")
            #expect(modes["./connections.json"] == "600")
            #expect(modes["./secrets/logs/LOGS_TOKEN.json"] == "600")
            #expect(modes["./secrets/primrose.landing/STRIPE_KEY.json"] == "600")
            let kept = try await host.disk.read(URL(filePath: folder + "/secrets/primrose.landing/STRIPE_KEY.json"))
            let file = try JSONDecoder().decode(JSONValue.self, from: kept)
            #expect(file["value"] == .string("sk_live_1\nsecond line"))

            // Changed on the Mac: the new value goes, the removed connection goes with its secrets.
            source.connections = [Self.landing]
            source.secrets = [stripe: "sk_live_2"]
            let second = try await ConnectionsSync.bring(connections, to: source)
            #expect(second.removed == ["logs"])
            #expect(second.secretsPut == [stripe])
            #expect(try await connections.list() == [Self.landing])
            #expect(try await connections.secrets().map(\.key) == [stripe])
            #expect(try await host.disk.exists(URL(filePath: folder + "/secrets/logs/LOGS_TOKEN.json")) == false)

            // A host away while the Mac changed catches up on its next sync.
            let away = try await connectionsClient(of: host)
            await away.disconnect()
            var edited = Self.landing
            edited.binding = .none
            source.connections = [edited, Self.logs]
            await #expect(throws: HostError.offline) {
                try await ConnectionsSync.bring(HostConnections(client: away), to: source)
            }
            try await ConnectionsSync.bring(HostConnections(client: try await connectionsClient(of: host)), to: source)
            #expect(try await connections.list() == [Self.logs, edited])

            // The sync turned off: nothing stays.
            try await ConnectionsSync.bring(connections, to: .none)
            #expect(try await connections.list().isEmpty)
            #expect(try await connections.secrets().isEmpty)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aNameThatWouldReachOutOfTheFolderIsRefused(kind: HostKind) async throws {
        try await withConnectionsHost(kind) { host, _ in
            let connections = HostConnections(client: try await connectionsClient(of: host))
            await #expect(throws: HostError.refused(.invalidName)) {
                try await connections.put(SyncedConnection(name: "../escape", definition: .null))
            }
            await #expect(throws: HostError.refused(.invalidName)) {
                try await connections.putSecret(SecretKey(connection: "..", name: "TOKEN"), value: "x", stamp: "s")
            }
            await #expect(throws: HostError.refused(.invalidName)) {
                try await connections.putSecret(SecretKey(connection: "logs", name: "../TOKEN"), value: "x", stamp: "s")
            }
            #expect(try await connections.secrets().isEmpty)
        }
    }

    @Test func aHostThatDoesNotSyncConnectionsHasNoSuchMethods() async throws {
        let host = InProcessHost()
        let connections = HostConnections(client: try await connectionsClient(of: host))
        await #expect(throws: HostError.versionMismatch) {
            _ = try await connections.list()
        }
        withExtendedLifetime(host) {}
    }
}
