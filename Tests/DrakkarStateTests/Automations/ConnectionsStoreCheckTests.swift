import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Holds `ssh-keyscan` back until the test lets it answer: a check stays under way for as long as it needs.
private actor ScanGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@MainActor
@Suite("When connections get checked", .hangGuard)
struct ConnectionsStoreCheckTests {
    private static let host = Connection(
        name: "prod-logs",
        kind: .ssh(SSHServer(host: "example.com", user: "deploy", key: .file("~/.ssh/id_ed25519")))
    )
    private static let notTrusted = MCPServerStatus.failed(reason: ConnectionsStore.notTrusted)

    /// A store over a host nobody trusted yet; a scan waits for `gate`, when there is one.
    private func fixture(gate: ScanGate? = nil) throws -> AutomationsFixture {
        let fixture = try AutomationsFixture()
        fixture.processes.answer { request in
            guard request.executable.hasSuffix("ssh-keyscan") else {
                return ProcessResult(status: 0, stdout: Data("256 SHA256:firstkey host".utf8))
            }
            await gate?.pass()
            return ProcessResult(status: 0, stdout: Data("example.com ssh-ed25519 firstkey".utf8))
        }
        return fixture
    }

    /// Writes connections past the store, so that none of them has been checked, and reads them.
    private func seed(_ connections: [Connection], in fixture: AutomationsFixture) async throws {
        let outside = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        for connection in connections { _ = try await outside.saveFromForm(connection, replacing: nil) }
        await fixture.connections.refresh()
    }

    private func scans(_ fixture: AutomationsFixture) -> Int {
        fixture.processes.requests.filter { $0.executable.hasSuffix("ssh-keyscan") }.count
    }

    /// A stdio server that notes each start in a file named after it and ends, which fails its check.
    private func server(_ name: String, in fixture: AutomationsFixture) -> Connection {
        let script = #"echo started >> "$0""#
        let starts = startsFile(of: name, in: fixture).path(percentEncoded: false)
        return Connection(
            name: name,
            kind: .mcpStdio(MCPStdioServer(command: "/bin/sh", args: ["-c", script, starts]))
        )
    }

    private func startsFile(of name: String, in fixture: AutomationsFixture) -> URL {
        fixture.base.appending(path: "\(name)-starts")
    }

    private func starts(of name: String, in fixture: AutomationsFixture) -> Int {
        let noted = (try? String(contentsOf: startsFile(of: name, in: fixture), encoding: .utf8)) ?? ""
        return noted.split(separator: "\n").count
    }

    private func hasFailed(_ name: String, in store: ConnectionsStore) -> Bool {
        if case .failed = store.statuses[name] { true } else { false }
    }

    @Test("checkOnce checks one time only and asks nobody to trust the host")
    func checkOnceRunsOnce() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        #expect(store.statuses["prod-logs"] == nil)

        store.checkOnce("prod-logs")
        #expect(await eventually { store.statuses["prod-logs"] == Self.notTrusted })
        #expect(store.hostQuestions["prod-logs"] == nil)

        store.checkOnce("prod-logs")
        #expect(store.statuses["prod-logs"] == Self.notTrusted)
        #expect(scans(fixture) == 1)
        store.stop()
    }

    @Test("checkOnce leaves a check under way alone, and its question stands")
    func checkOnceKeepsCheckUnderWay() async throws {
        let gate = ScanGate()
        let fixture = try fixture(gate: gate)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)

        store.check("prod-logs", asksToTrust: true)
        #expect(await eventually { scans(fixture) == 1 })
        store.checkOnce("prod-logs")
        await gate.open()

        #expect(await eventually { store.hostQuestions["prod-logs"] != nil })
        #expect(store.statuses["prod-logs"] == .connecting)
        #expect(scans(fixture) == 1)
        store.stop()
    }

    @Test("Add SSH keeps its question whichever way the new row comes into view")
    func addedHostStillAsks() async throws {
        let fixture = try fixture()
        let store = fixture.connections

        try await store.save(Self.host, replacing: nil)
        store.checkOnce("prod-logs")
        store.check("prod-logs", asksToTrust: true)
        store.checkOnce("prod-logs")

        #expect(await eventually { store.hostQuestions["prod-logs"] != nil })
        #expect(store.statuses["prod-logs"] == .connecting)
        store.stop()
    }

    @Test("A row shown before its check asks to trust still gets the question")
    func shownBeforeTheQuestion() async throws {
        let gate = ScanGate()
        let fixture = try fixture(gate: gate)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)

        store.checkOnce("prod-logs")
        store.check("prod-logs", asksToTrust: true)
        await gate.open()

        #expect(await eventually { store.hostQuestions["prod-logs"] != nil })
        store.stop()
    }

    @Test("Test connection checks again after checkOnce")
    func testChecksAgain() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        store.checkOnce("prod-logs")
        #expect(await eventually { store.statuses["prod-logs"] == Self.notTrusted })

        store.check("prod-logs", asksToTrust: true)

        #expect(await eventually { store.hostQuestions["prod-logs"] != nil })
        #expect(scans(fixture) == 2)
        store.stop()
    }

    @Test("A rename during a check leaves the new name unchecked: no status stuck on connecting, and it gets a check")
    func renameWhileConnecting() async throws {
        let gate = ScanGate()
        let fixture = try fixture(gate: gate)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        store.checkOnce("prod-logs")
        #expect(store.statuses["prod-logs"] == .connecting)
        #expect(await eventually { scans(fixture) == 1 })

        try await store.rename("prod-logs", to: "edge-logs")

        #expect(store.statuses["prod-logs"] == nil)
        #expect(store.statuses["edge-logs"] == nil)

        store.checkOnce("edge-logs")
        #expect(store.statuses["edge-logs"] == .connecting)
        #expect(await eventually { scans(fixture) == 2 })
        await gate.open()

        #expect(await eventually { store.statuses["edge-logs"] == Self.notTrusted })
        #expect(store.statuses["prod-logs"] == nil)
        store.stop()
    }

    @Test("A rename after a check takes its status and the mark along, as the list first holds the new name")
    func renameAfterCheck() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        store.checkOnce("prod-logs")
        #expect(await eventually { store.statuses["prod-logs"] == Self.notTrusted })

        var listedAtOnce = false
        try await store.rename("prod-logs", to: "edge-logs") {
            listedAtOnce = store.entry(named: "edge-logs") != nil
        }

        #expect(listedAtOnce)
        #expect(store.statuses["prod-logs"] == nil)
        #expect(store.statuses["edge-logs"] == Self.notTrusted)
        store.checkOnce("edge-logs")
        #expect(store.statuses["edge-logs"] == Self.notTrusted)
        #expect(scans(fixture) == 1)
        store.stop()
    }

    @Test("A delete during a check stops it: its late answer writes no status for a name that is gone")
    func deleteDuringCheck() async throws {
        let gate = ScanGate()
        let fixture = try fixture(gate: gate)
        try await seed([Self.host], in: fixture)
        let connections = fixture.connections
        connections.check(Self.host.name)
        #expect(await eventually { scans(fixture) == 1 })
        #expect(connections.statuses[Self.host.name] == .connecting)

        _ = try await connections.delete(Self.host.name)
        #expect(connections.statuses[Self.host.name] == nil)
        await gate.open()
        try await Task.sleep(for: .milliseconds(200))
        #expect(connections.statuses[Self.host.name] == nil)
    }

    @Test("Delete drops the mark, Undo checks as it always did")
    func deleteAndUndo() async throws {
        let fixture = try fixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.host, replacing: nil)
        #expect(await eventually { store.statuses["prod-logs"] == Self.notTrusted })

        try await store.delete("prod-logs")
        #expect(store.statuses["prod-logs"] == nil)
        try await store.undoDelete("prod-logs")

        #expect(await eventually { store.statuses["prod-logs"] == Self.notTrusted })
        #expect(scans(fixture) == 2)
        store.checkOnce("prod-logs")
        #expect(store.statuses["prod-logs"] == Self.notTrusted)
        #expect(scans(fixture) == 2)

        try await store.delete("prod-logs")
        try await seed([Self.host], in: fixture)
        store.checkOnce("prod-logs")

        #expect(store.statuses["prod-logs"] == .connecting)
        #expect(await eventually { store.statuses["prod-logs"] == Self.notTrusted })
        #expect(scans(fixture) == 3)
        store.stop()
    }

    @Test("Checking for the Tools tab asks MCP servers only, and only the first time")
    func toolsCheckServersOnce() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        let secret = Connection(name: "TELEGRAM_TOKEN", kind: .secret)
        try await seed([server("tracker", in: fixture), Self.host, secret], in: fixture)

        store.checkServersOnce()

        #expect(await eventually { hasFailed("tracker", in: store) })
        #expect(store.statuses["prod-logs"] == nil)
        #expect(store.statuses["TELEGRAM_TOKEN"] == nil)
        #expect(scans(fixture) == 0)
        #expect(starts(of: "tracker", in: fixture) == 1)

        // A server added since gets its check from the same call, after `tracker`'s: its end says that call is over.
        try await seed([server("vault", in: fixture)], in: fixture)
        // A second check would replace this with its own `connecting`.
        store.show(.needsSignIn, of: "tracker")
        store.checkServersOnce()

        #expect(await eventually { hasFailed("vault", in: store) })
        #expect(starts(of: "vault", in: fixture) == 1)
        #expect(starts(of: "tracker", in: fixture) == 1)
        #expect(store.statuses["tracker"] == .needsSignIn)
        store.stop()
    }

    @Test("ssh's last line goes into the sentence without its line end, its ssh: and its full stop")
    func sshLastLine() {
        let timedOut = "ssh: connect to host 192.0.2.10 port 2222: Operation timed out\r\n"
        #expect(
            ConnectionsStore.lastLine(of: timedOut)
                == "connect to host 192.0.2.10 port 2222: Operation timed out: the server did not answer within 15 "
                + "seconds"
        )
        let refused = "Warning: added.\nPermission denied (publickey).\n\n"
        #expect(ConnectionsStore.lastLine(of: refused) == "Permission denied (publickey)")
        #expect(ConnectionsStore.lastLine(of: " \n") == "the server refused")
    }
}
