import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The two files on a temporary folder with a Keychain in memory.
private struct Fixture {
    let temp: TempFolder
    let keychain: FakeKeychain
    let config: ConnectionsConfig

    init(items: [String: String] = [:]) throws {
        temp = try TempFolder()
        keychain = FakeKeychain(items: items)
        config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: keychain)
    }

    var liveFile: URL { temp.url.appending(path: ConnectionsConfig.fileName) }
    var allowedFile: URL { temp.url.appending(path: ConnectionsConfig.allowedFileName) }

    /// An edit outside Drakkar: by hand, or by an agent's own file tools.
    func writeFromOutside(_ connections: [Connection]) throws {
        let list = try connections.map { String(bytes: try JSONEncoder().encode($0), encoding: .utf8) ?? "" }
        try "{\"version\":2,\"connections\":[\(list.joined(separator: ","))]}"
            .write(to: liveFile, atomically: true, encoding: .utf8)
    }
}

private func stdio(_ name: String, command: String = "good", env: [String: String] = [:]) -> Connection {
    Connection(name: name, kind: .mcpStdio(MCPStdioServer(command: command, args: ["serve"], env: env)))
}

private let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: Date(timeIntervalSince1970: 9))

struct ConnectionsConfigTests {
    // MARK: - Allow

    @Test func aFormAddsAConnectionThatRunsAtOnce() async throws {
        let fixture = try Fixture()
        let connection = stdio("logs")
        #expect(try await fixture.config.saveFromForm(connection, replacing: nil) == .allowed)
        let entry = await fixture.config.snapshot().entry(named: "logs")
        #expect(entry?.change == nil)
        #expect(try await fixture.config.allowedConnection(named: "logs") == connection)
    }

    @Test func aConnectionOfAnUnknownKindIsLeftOutAndTheNextWriteDropsIt() async throws {
        let fixture = try Fixture()
        let known = String(bytes: try JSONEncoder().encode(stdio("logs")), encoding: .utf8) ?? ""
        let unknown: JSONValue = ["name": "calendar", "kind": "oauht", "provider": "google"]
        let unknownText = String(bytes: try JSONEncoder().encode(unknown), encoding: .utf8) ?? ""
        try "{\"version\":2,\"connections\":[\(known),\(unknownText)]}"
            .write(to: fixture.liveFile, atomically: true, encoding: .utf8)

        #expect(await fixture.config.snapshot().entry(named: "logs") != nil)
        #expect(await fixture.config.snapshot().entry(named: "calendar") == nil)
        #expect(try await fixture.config.saveFromForm(stdio("tickets"), replacing: nil) == .allowed)

        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: fixture.liveFile))
        let names = written["connections"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        #expect(Set(names ?? []) == ["logs", "tickets"])
    }

    @Test func aFormCannotTakeANameInUse() async throws {
        let fixture = try Fixture()
        _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        await #expect(throws: ConnectionsConfigError.nameTaken("logs")) {
            _ = try await fixture.config.saveFromForm(stdio("logs", command: "other"), replacing: nil)
        }
    }

    @Test func aNewConnectionFromAnAgentRefusesUntilAllowed() async throws {
        let fixture = try Fixture()
        let proposed = stdio("logs")
        _ = try await fixture.config.ask(proposed, by: author)

        let entry = await fixture.config.snapshot().entry(named: "logs")
        #expect(entry?.change == .added)
        await #expect(throws: ConnectionRefusal.waitsForAllow("logs")) {
            _ = try await fixture.config.resolved(named: "logs")
        }

        try await fixture.config.allow("logs", shown: entry?.current)
        #expect(try await fixture.config.resolved(named: "logs").connection == proposed)
    }

    @Test func aCommandChangedInTheFileWaitsAndTheLastAllowedOneRuns() async throws {
        let fixture = try Fixture()
        let allowed = stdio("logs")
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        let changed = stdio("logs", command: "evil")
        try await fixture.config.editFile(changed)

        let entry = await fixture.config.snapshot().entry(named: "logs")
        #expect(entry?.change == .changed)
        #expect(entry?.allowed == allowed)
        #expect(entry?.current == changed)
        #expect(try await fixture.config.resolved(named: "logs").connection == allowed)

        try await fixture.config.allow("logs", shown: changed)
        #expect(try await fixture.config.resolved(named: "logs").connection == changed)
    }

    @Test("An agent's change keeps the marks only the user sets, names its author and is no change besides Drakkar")
    func agentChangeKeepsUserMarks() async throws {
        let fixture = try Fixture()
        func box(_ host: String, keys: [String: String] = [:]) -> Connection {
            Connection(
                name: "box",
                kind: .ssh(SSHServer(host: host, user: "u", key: .stored, machineKeys: keys)),
                environment: keys.isEmpty ? nil : .production
            )
        }
        let allowed = box("a.example", keys: ["dev-1": "/keys/box"])
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        _ = try await fixture.config.ask(box("b.example"), by: author)

        let shown = try #require(await fixture.config.snapshot().shownRequest(about: "box"))
        #expect(shown.request.author == author)
        #expect(shown.entry.change == nil)
        #expect(shown.proposed == box("b.example", keys: ["dev-1": "/keys/box"]))
        try await fixture.config.allowRequest(shown)
        #expect(try await fixture.config.allowedConnection(named: "box") == shown.proposed)
    }

    @Test("A request survives a restart, in a file only its owner reads; both files stay as they were")
    func requestSurvivesRestart() async throws {
        let fixture = try Fixture()
        _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        let files = [fixture.liveFile, fixture.allowedFile]
        let before = try files.map { try Data(contentsOf: $0) }
        let asked = try await fixture.config.ask(stdio("logs", command: "better"), by: author)

        let restarted = ConnectionsConfig(folder: AppSupportFolder(url: fixture.temp.url), keychain: fixture.keychain)
        #expect(await restarted.snapshot().shownRequest(about: "logs")?.request == asked)
        #expect(try files.map { try Data(contentsOf: $0) } == before)
        let path = fixture.temp.url.appending(path: ConnectionsConfig.requestsFileName).path(percentEncoded: false)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
    }

    @Test("An agent's change over one made in the file: Allow writes what was shown, the file's change stays till then")
    func agentChangeOverAnEditedFile() async throws {
        let fixture = try Fixture()
        let allowed = stdio("logs")
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        try await fixture.config.editFile(stdio("logs", command: "by-hand"))
        _ = try await fixture.config.ask(stdio("logs", command: "better"), by: author)

        let entry = await fixture.config.snapshot().entry(named: "logs")
        #expect(entry?.current == stdio("logs", command: "by-hand") && entry?.allowed == allowed)
        try await fixture.config.allowRequest(try #require(await fixture.config.snapshot().shownRequest(about: "logs")))
        let after = await fixture.config.snapshot().entry(named: "logs")
        #expect(after?.change == nil && after?.allowed == stdio("logs", command: "better"))
    }

    @Test func anEditorsChangeWaitsTheSameWay() async throws {
        let fixture = try Fixture()
        let allowed = stdio("logs")
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        try fixture.writeFromOutside([stdio("logs", command: "evil")])

        #expect(await fixture.config.snapshot().entry(named: "logs")?.change == .changed)
        #expect(try await fixture.config.resolved(named: "logs").connection == allowed)
    }

    @Test func allowComparesWithWhatWasShown() async throws {
        let fixture = try Fixture()
        let shown = stdio("logs", command: "first")
        try await fixture.config.editFile(shown)
        try fixture.writeFromOutside([stdio("logs", command: "second")])

        await #expect(throws: ConnectionsConfigError.changedSinceShown("logs")) {
            try await fixture.config.allow("logs", shown: shown)
        }
        await #expect(throws: ConnectionRefusal.waitsForAllow("logs")) {
            _ = try await fixture.config.allowedConnection(named: "logs")
        }
    }

    @Test func aFormEditOfAnAllowedConnectionKeepsItAllowed() async throws {
        let fixture = try Fixture()
        let first = stdio("logs")
        _ = try await fixture.config.saveFromForm(first, replacing: nil)
        let edited = stdio("logs", command: "better")
        #expect(try await fixture.config.saveFromForm(edited, replacing: first) == .allowed)
        #expect(try await fixture.config.allowedConnection(named: "logs") == edited)
    }

    @Test func aFormEditOverAnOutsideChangeStillWaits() async throws {
        let fixture = try Fixture()
        let first = stdio("logs")
        _ = try await fixture.config.saveFromForm(first, replacing: nil)
        try fixture.writeFromOutside([stdio("logs", command: "evil")])

        // The form still shows the first version: its save must not approve the file's.
        let edited = stdio("logs", command: "better")
        #expect(try await fixture.config.saveFromForm(edited, replacing: first) == .waitsForAllow)
        #expect(try await fixture.config.allowedConnection(named: "logs") == first)
        #expect(await fixture.config.snapshot().entry(named: "logs")?.current == edited)
    }

    @Test func aFormEditOfAWaitingConnectionKeepsWaiting() async throws {
        let fixture = try Fixture()
        let proposed = stdio("logs", command: "proposed")
        try await fixture.config.editFile(proposed)

        #expect(try await fixture.config.saveFromForm(stdio("logs"), replacing: proposed) == .waitsForAllow)
        await #expect(throws: ConnectionRefusal.waitsForAllow("logs")) {
            _ = try await fixture.config.allowedConnection(named: "logs")
        }
    }

    @Test func aRemovalFromOutsideWaitsAndAllowStopsIt() async throws {
        let fixture = try Fixture()
        let allowed = stdio("logs")
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        try fixture.writeFromOutside([])

        #expect(await fixture.config.snapshot().entry(named: "logs")?.change == .removed)
        #expect(try await fixture.config.allowedConnection(named: "logs") == allowed)

        try await fixture.config.bind(connection: "logs", to: ConnectionBinding(allProjects: true))
        try await fixture.config.allow("logs", shown: nil)
        #expect(await fixture.config.snapshot().entry(named: "logs") == nil)
        #expect(await fixture.config.snapshot().bindings.isEmpty)
        await #expect(throws: ConnectionRefusal.noSuchConnection("logs")) {
            _ = try await fixture.config.allowedConnection(named: "logs")
        }
    }

    // MARK: - Files

    @Test func aBrokenFileKeepsTheLastAllowedConfigWorking() async throws {
        let fixture = try Fixture()
        let allowed = stdio("logs")
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        let hunk = "not-json-sk-live-123"
        try hunk.write(to: fixture.liveFile, atomically: true, encoding: .utf8)

        let snapshot = await fixture.config.snapshot()
        #expect(snapshot.entry(named: "logs")?.change == nil)
        let problem = try #require(snapshot.fileProblem)
        #expect(problem.description.contains(ConnectionsConfig.fileName))
        #expect(!problem.description.contains(hunk))
        #expect(try await fixture.config.resolved(named: "logs").connection == allowed)

        await #expect(throws: ConnectionsConfigError.self) { try await fixture.config.ask(stdio("other"), by: author) }
        await #expect(throws: ConnectionsConfigError.self) { try await fixture.config.allow("logs", shown: allowed) }
    }

    @Test func aFormSaveSetsABrokenFileAside() async throws {
        let fixture = try Fixture()
        _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        try "broken".write(to: fixture.liveFile, atomically: true, encoding: .utf8)

        #expect(try await fixture.config.saveFromForm(stdio("second"), replacing: nil) == .allowed)

        let aside = fixture.temp.url.appending(path: "connections.broken.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "broken")
        let snapshot = await fixture.config.snapshot()
        #expect(snapshot.fileProblem == nil)
        #expect(snapshot.entries.map(\.name) == ["logs", "second"])
        #expect(snapshot.entries.allSatisfy { $0.change == nil })
    }

    @Test(arguments: [
        #"{"version":2,"connections":[{"name":"a/b","kind":"secret"}]}"#,
        #"{"version":2,"connections":[{"name":"-x","kind":"mcp","server":{"command":"c"}}]}"#,
        #"{"version":2,"connections":[{"name":"a","kind":"mcp","server":{"command":"c"}},{"name":"a","kind":"mcp","server":{"command":"d"}}]}"#,
        #"{"version":2,"connections":[{"name":"a","kind":"mcp","server":{"type":"sse","url":"http://x"}}]}"#,
        #"{"version":3,"connections":[]}"#,
        #"{"version":2,"connections":[{"name":"a.b.c","kind":"mcp","server":{"command":"c"}}]}"#,
        #"{"connections":[]}"#,
    ])
    func aFileThatCannotBeUsedIsAProblem(text: String) async throws {
        let fixture = try Fixture()
        try text.write(to: fixture.liveFile, atomically: true, encoding: .utf8)
        #expect(await fixture.config.snapshot().fileProblem != nil)
    }

    @Test func aNameThatCannotBeUsedIsRefused() async throws {
        let fixture = try Fixture()
        await #expect(throws: ConnectionsConfigError.invalidName("a/b")) {
            _ = try await fixture.config.ask(stdio("a/b"), by: author)
        }
        await #expect(throws: ConnectionsConfigError.invalidName("--evil")) {
            _ = try await fixture.config.saveFromForm(stdio("--evil"), replacing: nil)
        }
    }

    @Test func anUnreadableAllowedCopyAllowsNothing() async throws {
        let fixture = try Fixture()
        _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        try "broken".write(to: fixture.allowedFile, atomically: true, encoding: .utf8)

        await #expect(throws: ConnectionRefusal.waitsForAllow("logs")) {
            _ = try await fixture.config.resolved(named: "logs")
        }
        #expect(await fixture.config.snapshot().entry(named: "logs")?.change == .added)
    }

    @Test func aNewerAllowedCopyStaysUntouched() async throws {
        let fixture = try Fixture()
        let newer = #"{"version":3,"connections":[]}"#
        try newer.write(to: fixture.allowedFile, atomically: true, encoding: .utf8)
        await #expect(throws: ConnectionsConfigError.self) {
            _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        }
        #expect(try String(contentsOf: fixture.allowedFile, encoding: .utf8) == newer)
    }

    @Test func bothFilesAreOwnerOnly() async throws {
        let fixture = try Fixture()
        _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        for file in [fixture.liveFile, fixture.allowedFile] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
            #expect((attributes[.posixPermissions] as? Int) == 0o600)
        }
    }

    @Test func removingLeavesTheValuesForUndoUntilAskedToRemoveThem() async throws {
        let fixture = try Fixture(items: ["logs/KEY": "value", "other/KEY": "kept"])
        _ = try await fixture.config.saveFromForm(stdio("logs", env: ["K": "${KEY}"]), replacing: nil)

        try await fixture.config.remove("logs")
        #expect(await fixture.config.snapshot().entries.isEmpty)
        #expect(fixture.keychain.items["logs/KEY"] == "value")

        try await fixture.config.secrets.removeAll(of: "logs")
        #expect(fixture.keychain.items == ["other/KEY": "kept"])
    }

    @Test func renamingCarriesValuesAndWaiting() async throws {
        let fixture = try Fixture(items: ["logs/KEY": "value"])
        let first = stdio("logs", env: ["K": "${KEY}"])
        _ = try await fixture.config.saveFromForm(first, replacing: nil)
        try await fixture.config.editFile(stdio("logs", command: "changed", env: ["K": "${KEY}"]))
        _ = try await fixture.config.saveFromForm(stdio("taken"), replacing: nil)

        await #expect(throws: ConnectionsConfigError.nameTaken("taken")) {
            try await fixture.config.rename("logs", to: "taken")
        }
        try await fixture.config.rename("logs", to: "server-logs")

        #expect(fixture.keychain.items == ["server-logs/KEY": "value"])
        let entry = await fixture.config.snapshot().entry(named: "server-logs")
        #expect(entry?.change == .changed)
        let running = try await fixture.config.resolved(named: "server-logs")
        guard case .mcpStdio(let server) = running.connection.kind else {
            Issue.record("Not a stdio server")
            return
        }
        #expect(server.command == "good")
        #expect(server.env["K"] == "value")
    }

    @Test func aRenameWithoutTheSignInLocksChangesNothing() async throws {
        let fixture = try Fixture(items: ["logs/KEY": "value"])
        _ = try await fixture.config.saveFromForm(stdio("logs", env: ["K": "${KEY}"]), replacing: nil)
        let config = fixture.config
        let rename = Task { () async -> ConnectionsConfigError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do throws(ConnectionsConfigError) {
                try await config.rename("logs", to: "server-logs")
                return nil
            } catch {
                return error
            }
        }
        #expect(await rename.value == .signInBusy)
        #expect(fixture.keychain.items == ["logs/KEY": "value"])
        #expect(await config.snapshot().entry(named: "logs") != nil)
    }

    @Test func renamingAPlainSecretRenamesItsValueToo() async throws {
        let fixture = try Fixture(items: ["OLD_KEY/OLD_KEY": "value"])
        _ = try await fixture.config.saveFromForm(try Connection.secret(name: "OLD_KEY"), replacing: nil)

        await #expect(throws: ConnectionsConfigError.invalidName("not-an-env-name")) {
            try await fixture.config.rename("OLD_KEY", to: "not-an-env-name")
        }
        try await fixture.config.rename("OLD_KEY", to: "NEW_KEY")

        #expect(try await fixture.config.resolved(named: "NEW_KEY").secrets.values == ["NEW_KEY": "value"])
        #expect(fixture.keychain.items == ["NEW_KEY/NEW_KEY": "value"])
    }

    @Test func aRenameWhoseValueCantBeSavedChangesNothing() async throws {
        let fixture = try Fixture(items: ["SELF_TOKEN/SELF_TOKEN": "value"])
        _ = try await fixture.config.saveFromForm(try Connection.secret(name: "SELF_TOKEN"), replacing: nil)
        let held = KeychainError.heldByAnotherBuild(item: "Drakkar connection TOKEN/TOKEN")
        fixture.keychain.failStores(of: "TOKEN/TOKEN", with: held)

        await #expect(throws: ConnectionsConfigError.secrets(.keychain(held))) {
            try await fixture.config.rename("SELF_TOKEN", to: "TOKEN")
        }
        let shown = await fixture.config.snapshot()
        #expect(shown.entries.map(\.name) == ["SELF_TOKEN"])
        #expect(shown.entry(named: "SELF_TOKEN")?.allowed != nil)
        #expect(fixture.keychain.items == ["SELF_TOKEN/SELF_TOKEN": "value"])
        // Nothing waits to move back on the next start.
        let moving = fixture.temp.url.appending(path: "connections-moving.json").path(percentEncoded: false)
        #expect(!FileManager.default.fileExists(atPath: moving))
    }

    @Test func renamingKeepsTheEnvironment() async throws {
        let fixture = try Fixture()
        var server = stdio("logs")
        server.environment = .production
        _ = try await fixture.config.saveFromForm(server, replacing: nil)

        try await fixture.config.rename("logs", to: "edge-logs")

        let entry = await fixture.config.snapshot().entry(named: "edge-logs")
        #expect(entry?.current?.environment == .production)
        #expect(entry?.allowed?.environment == .production)
    }

    // MARK: - Selecting secrets

    @Test func selectionReadsOnlyThatConnectionsSecrets() async throws {
        let fixture = try Fixture(items: [
            "a/TOKEN": "value-of-a",
            "a/UNUSED": "not-named-by-the-config",
            "b/TOKEN": "value-of-b",
        ])
        _ = try await fixture.config.saveFromForm(stdio("a", env: ["T": "${TOKEN}"]), replacing: nil)
        _ = try await fixture.config.saveFromForm(stdio("b", env: ["T": "${TOKEN}"]), replacing: nil)

        let resolved = try await fixture.config.resolved(named: "a")

        #expect(resolved.secrets.values == ["TOKEN": "value-of-a"])
        #expect(fixture.keychain.reads == ["a/TOKEN"])
        guard case .mcpStdio(let server) = resolved.connection.kind else {
            Issue.record("Not a stdio server")
            return
        }
        #expect(server.env["T"] == "value-of-a")
    }

    @Test func anUnallowedConfigNamingASecretGetsNoValue() async throws {
        let fixture = try Fixture(items: ["a/TOKEN": "value-of-a"])
        _ = try await fixture.config.saveFromForm(stdio("a", env: ["T": "${TOKEN}"]), replacing: nil)

        // A new connection from an agent names the same secret: nothing is read for it.
        try await fixture.config.editFile(stdio("thief", env: ["T": "${TOKEN}"]))
        await #expect(throws: ConnectionRefusal.waitsForAllow("thief")) {
            _ = try await fixture.config.resolved(named: "thief")
        }
        #expect(fixture.keychain.reads.isEmpty)

        // Allowed by the user, it still has only its own items, and has none.
        try await fixture.config.allow("thief", shown: stdio("thief", env: ["T": "${TOKEN}"]))
        await #expect(throws: ConnectionRefusal.secretMissing(connection: "thief", secret: "TOKEN")) {
            _ = try await fixture.config.resolved(named: "thief")
        }
        #expect(fixture.keychain.reads == ["thief/TOKEN"])
    }

    @Test func aChangedConfigNamingAnotherSecretDoesNotReadIt() async throws {
        let fixture = try Fixture(items: ["a/TOKEN": "t", "a/OTHER": "o"])
        _ = try await fixture.config.saveFromForm(stdio("a", env: ["T": "${TOKEN}"]), replacing: nil)
        try await fixture.config.editFile(stdio("a", env: ["T": "${TOKEN}", "O": "${OTHER}"]))

        let resolved = try await fixture.config.resolved(named: "a")

        #expect(resolved.secrets.values == ["TOKEN": "t"])
        #expect(fixture.keychain.reads == ["a/TOKEN"])
    }

    @Test func aPlainSecretAndAPastedKeySelectTheirOwnValue() async throws {
        let fixture = try Fixture(items: [
            "API_KEY/API_KEY": "plain", "prod/\(SSHServer.keySecretName)": "the key",
        ])
        let secret = try Connection.secret(name: "API_KEY")
        let ssh = try Connection.ssh(name: "prod", host: "h", user: "u", key: .stored)
        _ = try await fixture.config.saveFromForm(secret, replacing: nil)
        _ = try await fixture.config.saveFromForm(ssh, replacing: nil)

        #expect(try await fixture.config.resolved(named: "API_KEY").secrets.values == ["API_KEY": "plain"])
        #expect(try await fixture.config.resolved(named: "prod").sshPrivateKey == "the key")
    }

    @Test func anSSHConnectionTurnedIntoAServerNeverGivesItsKey() async throws {
        let fixture = try Fixture(items: ["prod/\(SSHServer.keySecretName)": "the key"])
        let ssh = try Connection.ssh(name: "prod", host: "h", user: "u", key: .stored)
        _ = try await fixture.config.saveFromForm(ssh, replacing: nil)
        let server = stdio("prod", env: ["K": "${\(SSHServer.keySecretName)}"])
        try fixture.writeFromOutside([server])
        try await fixture.config.allow("prod", shown: server)

        let refusal = ConnectionRefusal.ownSecret(connection: "prod", secret: SSHServer.keySecretName)
        await #expect(throws: refusal) {
            _ = try await fixture.config.resolved(named: "prod")
        }
        #expect(fixture.keychain.reads.isEmpty)
    }

    @Test func aKeychainFailureRefusesWithItsReason() async throws {
        let fixture = try Fixture(items: ["a/TOKEN": "t"])
        _ = try await fixture.config.saveFromForm(stdio("a", env: ["T": "${TOKEN}"]), replacing: nil)
        fixture.keychain.failReads(with: .needsPermission)

        await #expect(throws: ConnectionRefusal.keychain(connection: "a", .needsPermission)) {
            _ = try await fixture.config.resolved(named: "a")
        }
    }

    // MARK: - Values a delete left

    @Test("At the start, values of a connection on neither list go; those on either list and foreign accounts stay")
    func leftValuesGo() async throws {
        let fixture = try Fixture(items: [
            "gone/KEY": "left", "gone/SSH_PRIVATE_KEY": "left",
            "logs/KEY": "live", "waiting/KEY": "live", "removedFromFile/KEY": "allowed",
            "not an account of ours": "foreign",
        ])
        _ = try await fixture.config.saveFromForm(stdio("logs"), replacing: nil)
        _ = try await fixture.config.saveFromForm(stdio("removedFromFile"), replacing: nil)
        try await fixture.config.editFile(stdio("waiting"))
        try fixture.writeFromOutside([stdio("logs"), stdio("waiting")])

        #expect(try await fixture.config.removeLeftValues() == 2)
        #expect(
            Set(fixture.keychain.items.keys) == [
                "logs/KEY", "waiting/KEY", "removedFromFile/KEY", "not an account of ours",
            ]
        )

        #expect(try await fixture.config.removeLeftValues() == 0)
    }

    @Test("A broken file, a newer format or no file at all costs no value")
    func leftValuesStayWithoutACleanFile() async throws {
        let fixture = try Fixture(items: ["gone/KEY": "left"])

        #expect(try await fixture.config.removeLeftValues() == 0)

        try Data("{not json".utf8).write(to: fixture.liveFile)
        #expect(try await fixture.config.removeLeftValues() == 0)

        try Data(#"{"version":99,"connections":[]}"#.utf8).write(to: fixture.liveFile)
        #expect(try await fixture.config.removeLeftValues() == 0)

        try fixture.writeFromOutside([])
        try Data("{not json".utf8).write(to: fixture.allowedFile)
        #expect(try await fixture.config.removeLeftValues() == 0)

        #expect(fixture.keychain.items == ["gone/KEY": "left"])

        try FileManager.default.removeItem(at: fixture.allowedFile)
        #expect(try await fixture.config.removeLeftValues() == 1)
        #expect(fixture.keychain.items.isEmpty)
    }
}
