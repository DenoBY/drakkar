import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("The values of a connection through a rename Keychain stops halfway")
struct ConnectionRenameValuesTests {
    /// A connection with more than one value, the last of them by account name its `last`.
    struct Sample: Sendable, CustomTestStringConvertible {
        var connection: Connection
        var values: [String: String]
        var last: String
        var testDescription: String { connection.name }

        static let all = [
            Sample(
                connection: Connection(
                    name: "logs",
                    kind: .mcpStdio(MCPStdioServer(command: "serve", env: ["A": "${LOGS_A}", "B": "${LOGS_B}"]))
                ),
                values: ["LOGS_A": "a", "LOGS_B": "b"],
                last: "LOGS_B"
            ),
            Sample(
                connection: Connection(
                    name: "tracker",
                    kind: .mcpHTTP(
                        MCPHTTPServer(url: "https://tracker.example/mcp", headers: ["X-Key": "${TRACKER_KEY}"])
                    )
                ),
                values: [MCPSignIn.secretName: "{}", "TRACKER_KEY": "key"],
                last: "TRACKER_KEY"
            ),
            Sample(
                connection: Connection(name: "box", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored))),
                values: [SSHServer.passphraseSecretName: "phrase", SSHServer.keySecretName: "key"],
                last: SSHServer.keySecretName
            ),
        ]

        func items(under name: String) -> [String: String] {
            Dictionary(uniqueKeysWithValues: values.map { ("\(name)/\($0.key)", $0.value) })
        }
    }

    private let temp: TempFolder
    private let keychain = FakeKeychain()
    private let config: ConnectionsConfig

    init() throws {
        temp = try TempFolder()
        config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: keychain)
    }

    private var isMoving: Bool {
        FileManager.default.fileExists(atPath: temp.url.appending(path: "connections-moving.json").path)
    }

    private func add(_ sample: Sample) async throws {
        _ = try await config.saveFromForm(sample.connection, replacing: nil)
        for (account, value) in sample.items(under: sample.connection.name) {
            try await keychain.store(value, for: account)
        }
    }

    @Test("A value that can't be read keeps every value of the connection under its old name", arguments: Sample.all)
    func readFails(_ sample: Sample) async throws {
        try await add(sample)
        keychain.failReads(of: "\(sample.connection.name)/\(sample.last)")

        await #expect(throws: ConnectionsConfigError.self) {
            try await config.rename(sample.connection.name, to: "edge")
        }

        #expect(keychain.items == sample.items(under: sample.connection.name))
        #expect(!isMoving)
        #expect(try await config.removeLeftValues() == 0)
    }

    @Test("A value that can't be saved under the new name keeps every value under the old", arguments: Sample.all)
    func storeFails(_ sample: Sample) async throws {
        try await add(sample)
        keychain.failStores(of: "edge/\(sample.last)", with: .heldByAnotherBuild(item: "edge/\(sample.last)"))

        await #expect(throws: ConnectionsConfigError.self) {
            try await config.rename(sample.connection.name, to: "edge")
        }

        #expect(keychain.items == sample.items(under: sample.connection.name))
        #expect(!isMoving)
    }

    @Test(
        "An old item another build keeps, which can't go, keeps every value under the old name",
        arguments: Sample.all
    )
    func removalFails(_ sample: Sample) async throws {
        try await add(sample)
        let old = "\(sample.connection.name)/\(sample.last)"
        keychain.failRemovals(of: old, with: .heldByAnotherBuild(item: old))

        await #expect(throws: ConnectionsConfigError.self) {
            try await config.rename(sample.connection.name, to: "edge")
        }

        #expect(keychain.items == sample.items(under: sample.connection.name))
        #expect(await config.snapshot().entry(named: sample.connection.name) != nil)
        #expect(!isMoving)
    }

    @Test("A copy of the allowed that can't be saved keeps the file, the Allow and the values under the old name")
    func allowedCopyFails() async throws {
        let sample = Sample.all[0]
        try await add(sample)
        let live = temp.url.appending(path: ConnectionsConfig.fileName)
        let allowed = temp.url.appending(path: ConnectionsConfig.allowedFileName)
        let liveBefore = try Data(contentsOf: live)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: allowed.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: allowed.path) }

        await #expect(throws: ConnectionsConfigError.self) {
            try await config.rename(sample.connection.name, to: "edge")
        }

        #expect(try Data(contentsOf: live) == liveBefore)
        #expect(await config.snapshot().entry(named: sample.connection.name)?.change == nil)
        #expect(keychain.items == sample.items(under: sample.connection.name))
        #expect(!isMoving)
    }

    @Test("A move into a folder Keychain stops halfway keeps the values of every connection under the old names")
    func folderMoveFails() async throws {
        let samples = Sample.all
        for sample in samples { try await add(sample) }
        try await config.addFolder("prod")
        keychain.failRemovals(of: "box/\(SSHServer.keySecretName)", with: .refusedByUser)

        await #expect(throws: ConnectionsConfigError.self) { try await config.file("box", in: "prod") }

        let expected = samples.reduce(into: [String: String]()) { all, sample in
            all.merge(sample.items(under: sample.connection.name)) { first, _ in first }
        }
        #expect(keychain.items == expected)
    }

    @Test("At the start, an item Keychain won't let go keeps none of the others a delete left")
    func leftValuesPastOneThatStays() async throws {
        _ = try await config.saveFromForm(Sample.all[0].connection, replacing: nil)
        for account in ["a-gone/KEY", "b-gone/KEY", "c-gone/KEY", "logs/LOGS_A"] {
            try await keychain.store("v", for: account)
        }
        keychain.failRemovals(of: "a-gone/KEY", with: .heldByAnotherBuild(item: "a-gone/KEY"))

        await #expect(throws: ConnectionsConfigError.self) { _ = try await config.removeLeftValues() }

        #expect(Set(keychain.items.keys) == ["a-gone/KEY", "logs/LOGS_A"])
    }

    @Test("A deleted connection's values go past one Keychain won't let go")
    func removeAllPastOneThatStays() async throws {
        for account in ["logs/A", "logs/B", "logs/C"] { try await keychain.store("v", for: account) }
        keychain.failRemovals(of: "logs/A", with: .heldByAnotherBuild(item: "logs/A"))

        await #expect(throws: ConnectionSecretError.self) { try await config.secrets.removeAll(of: "logs") }

        #expect(Set(keychain.items.keys) == ["logs/A"])
    }
}
