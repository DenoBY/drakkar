import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// What the machines that sync connections get from this Mac: only what the user allowed, with the values Keychain
/// holds, never an SSH key or its passphrase, a bound folder with its project's root on this Mac.
struct ConnectionsSourceTests {
    /// `logs` allowed with its token; `tracker` changed by an agent since; `fresh` only proposed; `box` an SSH
    /// connection with a pasted key; `pay.STRIPE` in a folder bound to a project; `odd.X` in a folder `connections.json`
    /// binds elsewhere.
    private static let allowed = """
        {
          "connections" : [
            { "kind" : "mcp", "name" : "logs", "server" : { "command" : "logs-server",
              "env" : { "LOGS_TOKEN" : "${LOGS_TOKEN}", "KEY" : "${SSH_PRIVATE_KEY}" } } },
            { "kind" : "mcp", "name" : "tracker", "server" : { "url" : "https://one.example/mcp" } },
            { "host" : "db.example.com", "kind" : "ssh", "name" : "box", "port" : 22, "user" : "deploy" },
            { "kind" : "secret", "name" : "pay.STRIPE" },
            { "kind" : "secret", "name" : "odd.X" }
          ],
          "bound_to" : { "folders" : { "pay" : [ "/Users/me/Projects/pay/" ], "odd" : [ "/Users/me/Projects/one" ] } },
          "version" : 2
        }
        """
    private static let live = """
        {
          "connections" : [
            { "kind" : "mcp", "name" : "logs", "server" : { "command" : "logs-server",
              "env" : { "LOGS_TOKEN" : "${LOGS_TOKEN}", "KEY" : "${SSH_PRIVATE_KEY}" } } },
            { "kind" : "mcp", "name" : "tracker", "server" : { "url" : "https://two.example/mcp" } },
            { "kind" : "mcp", "name" : "fresh", "server" : { "url" : "https://fresh.example/mcp" } },
            { "host" : "db.example.com", "kind" : "ssh", "name" : "box", "port" : 22, "user" : "deploy" },
            { "kind" : "secret", "name" : "pay.STRIPE" },
            { "kind" : "secret", "name" : "odd.X" }
          ],
          "folders" : [
            { "connections" : [ "pay.STRIPE" ], "name" : "pay" },
            { "connections" : [ "odd.X" ], "name" : "odd", "project" : "/Users/me/Projects/two" }
          ],
          "version" : 2
        }
        """

    private func config(
        allowed: String = Self.allowed,
        keychain: FakeKeychain
    ) throws -> (ConnectionsConfig, TempFolder) {
        let temp = try TempFolder()
        try Data(Self.live.utf8).write(to: temp.url.appending(path: ConnectionsConfig.fileName))
        try Data(allowed.utf8).write(to: temp.url.appending(path: ConnectionsConfig.allowedFileName))
        return (ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: keychain), temp)
    }

    @Test func onlyTheAllowedVersionsGoWithTheirValuesAndNeverAnSSHKey() async throws {
        let keychain = FakeKeychain(items: [
            "logs/LOGS_TOKEN": "token-1",
            "logs/SSH_PRIVATE_KEY": "not this",
            "box/SSH_PRIVATE_KEY": "-----BEGIN KEY-----",
            "box/SSH_KEY_PASSPHRASE": "phrase",
            "pay.STRIPE/STRIPE": "sk_live_1",
            "fresh/TOKEN": "fresh-token",
        ])
        let (config, temp) = try config(keychain: keychain)
        let source = try await KeychainConnectionsSource(config: config).read(asking: false)

        // A folder connections.json binds elsewhere keeps the copy's binding.
        #expect(source.connections.map(\.name) == ["logs", "tracker", "box", "pay.STRIPE", "odd.X"])
        let tracker = try #require(source.connections.first { $0.name == "tracker" })
        #expect(tracker.definition["server"]?["url"]?.stringValue == "https://one.example/mcp")
        #expect(
            source.connections.first { $0.name == "pay.STRIPE" }?.binding
                == ConnectionBinding(projects: ["/Users/me/Projects/pay"])
        )
        #expect(source.connections.first { $0.name == "logs" }?.binding.isEmpty == true)
        #expect(
            source.secrets == [
                SecretKey(connection: "logs", name: "LOGS_TOKEN"): "token-1",
                SecretKey(connection: "pay.STRIPE", name: "STRIPE"): "sk_live_1",
            ]
        )
        // Neither an SSH key nor its passphrase is even read.
        #expect(!keychain.reads.contains { $0.hasSuffix("/SSH_PRIVATE_KEY") || $0.hasSuffix("/SSH_KEY_PASSPHRASE") })
        _ = temp
    }

    @Test func aSecretWithoutAValueIsLeftOutAndAKeychainFailureFailsTheRead() async throws {
        let keychain = FakeKeychain(items: ["pay.STRIPE/STRIPE": "sk_live_1"])
        let (config, temp) = try config(keychain: keychain)
        let source = try await KeychainConnectionsSource(config: config).read(asking: false)
        #expect(source.connections.count == 5)
        #expect(source.secrets == [SecretKey(connection: "pay.STRIPE", name: "STRIPE"): "sk_live_1"])

        keychain.failReads(with: .refusedByUser)
        await #expect(throws: ConnectionsSourceError.keychain(.refusedByUser)) {
            try await KeychainConnectionsSource(config: config).read(asking: true)
        }
        _ = temp
    }

    @Test func anAllowedCopyThatDoesNotReadFailsRatherThanReadAsNone() async throws {
        let (config, temp) = try config(allowed: "{", keychain: FakeKeychain())
        await #expect {
            try await KeychainConnectionsSource(config: config).read(asking: false)
        } throws: { error in
            if case .unreadable = error as? ConnectionsSourceError { return true }
            return false
        }
        // No copy at all is none allowed.
        try FileManager.default.removeItem(at: temp.url.appending(path: ConnectionsConfig.allowedFileName))
        #expect(try await KeychainConnectionsSource(config: config).read(asking: false) == AllowedConnections())
    }
}
