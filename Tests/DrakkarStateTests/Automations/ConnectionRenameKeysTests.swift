import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A kind of connection with what it keeps in Keychain.
enum ConnectionKeysSample: String, CaseIterable, Sendable {
    case stdio, http, ssh, secret

    var name: String {
        switch self {
        case .stdio: "logs"
        case .http: "tracker"
        case .ssh: "box"
        case .secret: "DEPLOY_TOKEN"
        }
    }

    var newName: String {
        switch self {
        case .stdio: "edge-logs"
        case .http: "issues"
        case .ssh: "edge-box"
        case .secret: "RELEASE_TOKEN"
        }
    }

    func connection(_ name: String) throws -> Connection {
        switch self {
        case .stdio:
            Connection(name: name, kind: .mcpStdio(MCPStdioServer(command: "serve", env: ["K": "${LOGS_KEY}"])))
        case .http:
            Connection(
                name: name,
                kind: .mcpHTTP(MCPHTTPServer(url: "https://tracker.example/mcp", headers: ["X-Key": "${TRACKER_KEY}"]))
            )
        case .ssh:
            Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
        case .secret:
            try Connection.secret(name: name)
        }
    }

    /// The items of the connection `name` in Keychain: a sign-in beside a server's key, a pasted key with its
    /// passphrase, a plain secret's value under its env name.
    func items(_ name: String) -> [String: String] {
        switch self {
        case .stdio: ["\(name)/LOGS_KEY": "logs key"]
        case .http: ["\(name)/TRACKER_KEY": "tracker key", "\(name)/\(MCPSignIn.secretName)": "{}"]
        case .ssh:
            [
                "\(name)/\(ConnectionSecrets.sshKeyName)": "pasted key",
                "\(name)/\(ConnectionSecrets.sshPassphraseName)": "passphrase",
            ]
        case .secret: ["\(name)/\(ConnectionName.short(of: name))": "token"]
        }
    }
}

@MainActor
@Suite("The keys of a renamed connection", .hangGuard)
struct ConnectionRenameKeysTests {
    private typealias Sample = ConnectionKeysSample

    private func add(_ sample: Sample, as name: String, in fixture: AutomationsFixture) async throws {
        for (account, value) in sample.items(name) { try await fixture.keychain.store(value, for: account) }
        try await fixture.connections.save(try sample.connection(name), replacing: nil)
    }

    /// Checks that `name` has every key of `sample`, as its card asks, and that Keychain holds nothing else, now or
    /// after a start removed what no connection names.
    private func expectKeys(
        of sample: Sample,
        under name: String,
        in fixture: AutomationsFixture,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let store = fixture.connections
        #expect(store.entry(named: name) != nil, "\(name) listed", sourceLocation: sourceLocation)
        for secret in try sample.connection(name).secretNames {
            #expect(try await store.hasValue(secret, in: name), "\(name)/\(secret)", sourceLocation: sourceLocation)
        }
        for (account, value) in sample.items(name) {
            #expect(try await fixture.keychain.value(of: account) == value, sourceLocation: sourceLocation)
        }
        let restart = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        #expect(try await restart.removeLeftValues() == 0, sourceLocation: sourceLocation)
        #expect(
            Set(try await fixture.keychain.accounts()) == Set(sample.items(name).keys),
            sourceLocation: sourceLocation
        )
    }

    @Test("A rename in the card keeps every key", arguments: ConnectionKeysSample.allCases)
    func renameInPlace(_ sample: ConnectionKeysSample) async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        try await add(sample, as: sample.name, in: fixture)

        try await fixture.connections.rename(sample.name, to: sample.newName)

        try await expectKeys(of: sample, under: sample.newName, in: fixture)
        fixture.connections.stop()
    }

    @Test("Moves in and out of folders and a folder's rename keep every key", arguments: ConnectionKeysSample.allCases)
    func folders(_ sample: ConnectionKeysSample) async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await add(sample, as: sample.name, in: fixture)

        try await store.addFolder("prod", moving: sample.name)
        try await expectKeys(of: sample, under: "prod.\(sample.name)", in: fixture)

        try await store.renameFolder("prod", to: "edge")
        try await expectKeys(of: sample, under: "edge.\(sample.name)", in: fixture)

        try await store.move("edge.\(sample.name)", to: nil)
        try await expectKeys(of: sample, under: sample.name, in: fixture)

        try await store.move(.connection(sample.name), to: ConnectionListPlace(folder: "edge"))
        try await expectKeys(of: sample, under: "edge.\(sample.name)", in: fixture)

        try await store.rename("edge.\(sample.name)", to: "edge.\(sample.newName)")
        try await expectKeys(of: sample, under: "edge.\(sample.newName)", in: fixture)

        try await store.deleteFolder("edge")
        try await expectKeys(of: sample, under: sample.newName, in: fixture)
        store.stop()
    }

    @Test("Undo of a delete brings every key back; a rename onto a deleted name takes only its own")
    func deleteAndUndo() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let sample = Sample.stdio
        try await add(sample, as: sample.name, in: fixture)

        try await store.delete(sample.name)
        try await store.undoDelete(sample.name)
        try await expectKeys(of: sample, under: sample.name, in: fixture)

        try await store.delete(sample.name)
        try await store.save(try sample.connection("other"), replacing: nil)
        try await fixture.keychain.store("other key", for: "other/LOGS_KEY")
        try await store.rename("other", to: sample.name)
        #expect(try await fixture.keychain.accounts() == ["\(sample.name)/LOGS_KEY"])
        #expect(try await fixture.keychain.value(of: "\(sample.name)/LOGS_KEY") == "other key")
        store.stop()
    }

    @Test("A rename while the start removes left values keeps the keys it moves")
    func renameDuringStartCleanup() async throws {
        let fixture = try AutomationsFixture(ownsJob: true)
        let sample = Sample.ssh
        let config = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        _ = try await config.saveFromForm(try sample.connection(sample.name), replacing: nil)
        for (account, value) in sample.items(sample.name) { try await fixture.keychain.store(value, for: account) }
        let gate = Latch()
        fixture.keychain.holdQuietListings(at: gate)
        let store = fixture.connections
        await store.start()

        let renaming = Task { try await store.rename(sample.name, to: sample.newName) }
        _ = await eventually(looks: 200) { store.entry(named: sample.newName) != nil }
        gate.open()
        try await renaming.value
        await store.leftValues?.value

        try await expectKeys(of: sample, under: sample.newName, in: fixture)
        store.stop()
    }
}
