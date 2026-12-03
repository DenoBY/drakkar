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
        try "{\"version\":1,\"connections\":[\(list.joined(separator: ","))]}"
            .write(to: liveFile, atomically: true, encoding: .utf8)
    }
}

private func stdio(_ name: String, command: String = "good", env: [String: String] = [:]) -> Connection {
    Connection(name: name, kind: .mcpStdio(MCPStdioServer(command: command, args: ["serve"], env: env)))
}

private func http(_ name: String, url: String, headers: [String: String] = [:]) -> Connection {
    Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: url, headers: headers)))
}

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
        try await fixture.config.propose(proposed)

        let entry = await fixture.config.snapshot().entry(named: "logs")
        #expect(entry?.change == .added)
        await #expect(throws: ConnectionRefusal.waitsForAllow("logs")) {
            _ = try await fixture.config.resolved(named: "logs")
        }

        try await fixture.config.allow("logs", shown: entry?.current)
        #expect(try await fixture.config.resolved(named: "logs").connection == proposed)
    }

    @Test func aChangedCommandWaitsAndTheLastAllowedOneRuns() async throws {
        let fixture = try Fixture()
        let allowed = stdio("logs")
        _ = try await fixture.config.saveFromForm(allowed, replacing: nil)
        let changed = stdio("logs", command: "evil")
        try await fixture.config.propose(changed)

        let entry = await fixture.config.snapshot().entry(named: "logs")
        #expect(entry?.change == .changed)
        #expect(entry?.allowed == allowed)
        #expect(entry?.current == changed)
        #expect(try await fixture.config.resolved(named: "logs").connection == allowed)

        try await fixture.config.allow("logs", shown: changed)
        #expect(try await fixture.config.resolved(named: "logs").connection == changed)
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
        try await fixture.config.propose(shown)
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
        try await fixture.config.propose(proposed)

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

        try await fixture.config.allow("logs", shown: nil)
        #expect(await fixture.config.snapshot().entry(named: "logs") == nil)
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

        await #expect(throws: ConnectionsConfigError.self) { try await fixture.config.propose(stdio("other")) }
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
        #"{"version":1,"connections":[{"name":"a/b","kind":"secret"}]}"#,
        #"{"version":1,"connections":[{"name":"-x","kind":"mcp","server":{"command":"c"}}]}"#,
        #"{"version":1,"connections":[{"name":"a","kind":"mcp","server":{"command":"c"}},{"name":"a","kind":"mcp","server":{"command":"d"}}]}"#,
        #"{"version":1,"connections":[{"name":"a","kind":"mcp","server":{"type":"sse","url":"http://x"}}]}"#,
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
            try await fixture.config.propose(stdio("a/b"))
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
        try await fixture.config.propose(stdio("logs", command: "changed", env: ["K": "${KEY}"]))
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

    // MARK: - What the yellow block shows

    @Test func theSummaryListsWhatRunsAndWhereSecretsGo() {
        let command = Connection(
            name: "db",
            kind: .mcpStdio(
                MCPStdioServer(
                    command: "npx",
                    args: ["-y", "--token=${TOKEN}"],
                    env: ["PASSWORD": "${PASSWORD}", "MODE": "ro"]
                )
            )
        )
        #expect(command.runSummary.target == .command(program: "npx", arguments: ["-y", "--token=${TOKEN}"]))
        #expect(
            command.runSummary.secrets.map { "\($0.secret) to \($0.destination)" } == [
                "TOKEN to argument 2", "PASSWORD to env PASSWORD",
            ]
        )

        let web = http("web", url: "https://x.dev/${PATH_KEY}", headers: ["Authorization": "Bearer ${TOKEN}"])
        #expect(web.runSummary.target == .url("https://x.dev/${PATH_KEY}"))
        #expect(
            web.runSummary.secrets.map { "\($0.secret) to \($0.destination)" } == [
                "PATH_KEY to the URL", "TOKEN to header Authorization",
            ]
        )

        let pastedKey = Connection(name: "prod", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
        #expect(pastedKey.runSummary.secrets.map(\.secret) == [ConnectionSecrets.sshKeyName])
        let fileKey = Connection(name: "prod", kind: .ssh(SSHServer(host: "h", user: "u", key: .file("/k"))))
        #expect(fileKey.runSummary.secrets.isEmpty)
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
        try await fixture.config.propose(stdio("thief", env: ["T": "${TOKEN}"]))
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
        try await fixture.config.propose(stdio("a", env: ["T": "${TOKEN}", "O": "${OTHER}"]))

        let resolved = try await fixture.config.resolved(named: "a")

        #expect(resolved.secrets.values == ["TOKEN": "t"])
        #expect(fixture.keychain.reads == ["a/TOKEN"])
    }

    @Test func aPlainSecretAndAPastedKeySelectTheirOwnValue() async throws {
        let fixture = try Fixture(items: [
            "API_KEY/API_KEY": "plain", "prod/\(ConnectionSecrets.sshKeyName)": "the key",
        ])
        let secret = try Connection.secret(name: "API_KEY")
        let ssh = try Connection.ssh(name: "prod", host: "h", user: "u", key: .stored)
        _ = try await fixture.config.saveFromForm(secret, replacing: nil)
        _ = try await fixture.config.saveFromForm(ssh, replacing: nil)

        #expect(try await fixture.config.resolved(named: "API_KEY").secrets.values == ["API_KEY": "plain"])
        #expect(try await fixture.config.resolved(named: "prod").sshPrivateKey == "the key")
    }

    @Test func aKeychainFailureRefusesWithItsReason() async throws {
        let fixture = try Fixture(items: ["a/TOKEN": "t"])
        _ = try await fixture.config.saveFromForm(stdio("a", env: ["T": "${TOKEN}"]), replacing: nil)
        fixture.keychain.failReads(with: .needsPermission)

        await #expect(throws: ConnectionRefusal.keychain(connection: "a", .needsPermission)) {
            _ = try await fixture.config.resolved(named: "a")
        }
    }

    // MARK: - For the adapter

    @Test func agentServersAreNeutralAndHoldNoSecretForStdio() async throws {
        let fixture = try Fixture(items: ["web/TOKEN": "tok", "cmd/KEY": "key"])
        _ = try await fixture.config.saveFromForm(stdio("cmd", env: ["K": "${KEY}"]), replacing: nil)
        let web = http("web", url: "https://x.dev/mcp", headers: ["Authorization": "Bearer ${TOKEN}"])
        _ = try await fixture.config.saveFromForm(web, replacing: nil)
        _ = try await fixture.config.saveFromForm(
            try Connection.ssh(name: "prod", host: "h", user: "u", key: .stored),
            replacing: nil
        )

        let servers = try await fixture.config.agentServers(named: ["cmd", "web", "prod"], program: "/App/Drakkar")

        #expect(
            servers == [
                AgentMCPServer(
                    name: "cmd",
                    transport: .stdio(MCPStdioServer(command: "/App/Drakkar", args: ["mcp:launch", "cmd"]))
                ),
                AgentMCPServer(
                    name: "web",
                    transport: .http(MCPHTTPServer(url: "https://x.dev/mcp", headers: ["Authorization": "Bearer tok"]))
                ),
                AgentMCPServer(
                    name: "prod",
                    transport: .stdio(MCPStdioServer(command: "/App/Drakkar", args: ["mcp:ssh", "prod"]))
                ),
            ]
        )
        #expect(fixture.keychain.reads == ["web/TOKEN"])
    }

    @Test func agentServersRefuseAnUnallowedOneAndAPlainSecret() async throws {
        let fixture = try Fixture()
        try await fixture.config.propose(stdio("new"))
        _ = try await fixture.config.saveFromForm(try Connection.secret(name: "KEY"), replacing: nil)

        await #expect(throws: ConnectionRefusal.waitsForAllow("new")) {
            _ = try await fixture.config.agentServers(named: ["new"], program: "/App/Drakkar")
        }
        await #expect(throws: ConnectionRefusal.notAServer("KEY")) {
            _ = try await fixture.config.agentServers(named: ["KEY"], program: "/App/Drakkar")
        }
    }

    @Test func aServersEnvironmentHasNoneOfDrakkarsOwn() {
        let server = MCPStdioServer(command: "c", env: ["KEY": "value", "PATH": "/own"])
        let environment = ConnectionEnvironment.forServer(
            base: [
                DrakkarEnvironment.token: "secret", DrakkarEnvironment.agentID: "1", "PATH": "/usr/bin", "HOME": "/h",
            ],
            server: server
        )
        #expect(environment == ["KEY": "value", "PATH": "/own", "HOME": "/h"])
    }

    @Test("A server gets none of the secrets the user's shell exports, only those its config names")
    func aServerGetsNoSecretOfTheShell() {
        let server = MCPStdioServer(command: "c", env: ["GITHUB_TOKEN": "its-own"])
        let environment = ConnectionEnvironment.forServer(
            base: [
                "GITHUB_TOKEN": "the-users", "NPM_TOKEN": "the-users", "DB_PASSWORD": "the-users",
                "DEPLOY_KEY": "the-users", "PATH": "/usr/bin", "HTTPS_PROXY": "http://proxy",
            ],
            server: server
        )
        #expect(environment == ["GITHUB_TOKEN": "its-own", "PATH": "/usr/bin", "HTTPS_PROXY": "http://proxy"])
    }

    @Test("A server gets none of what the agent signs in with, which a run keeps for the agent")
    func aServerGetsNoSignInOfTheAgent() {
        let signIn = [
            "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY",
            "AWS_SESSION_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "GOOGLE_APPLICATION_CREDENTIALS",
        ]
        var base = Dictionary(uniqueKeysWithValues: signIn.map { ($0, "sign-in") })
        base["HOME"] = "/h"
        let environment = ConnectionEnvironment.forServer(base: base, server: MCPStdioServer(command: "c"))
        #expect(environment == ["HOME": "/h"])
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
        try await fixture.config.propose(stdio("waiting"))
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
