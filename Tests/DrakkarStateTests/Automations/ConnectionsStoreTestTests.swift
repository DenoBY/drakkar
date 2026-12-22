import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Holds `ssh-keyscan` back until the test lets it answer: a test stays under way for as long as it needs.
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
@Suite("When connections get tested", .hangGuard)
struct ConnectionsStoreTestTests {
    private static let host = Connection(
        name: "prod-logs",
        kind: .ssh(SSHServer(host: "example.com", port: 2222, user: "deploy", key: .file("~/.ssh/id_ed25519")))
    )
    private static let key = SSHHostKey(line: "[example.com]:2222 ssh-ed25519 firstkey", fingerprint: "SHA256:firstkey")

    /// A store over a host nobody trusted yet; a scan waits for `gate`, when there is one, and `ssh` ends as `signIn`
    /// says.
    private func fixture(
        gate: ScanGate? = nil,
        signIn: ProcessResult = ProcessResult(status: 0)
    ) throws -> AutomationsFixture {
        let fixture = try AutomationsFixture(watchesConnections: true)
        fixture.processes.answer { request in
            if request.executable.hasSuffix("/ssh") { return signIn }
            guard request.executable.hasSuffix("ssh-keyscan") else {
                return ProcessResult(status: 0, stdout: Data("256 SHA256:firstkey host".utf8))
            }
            await gate?.pass()
            return ProcessResult(status: 0, stdout: Data("[example.com]:2222 ssh-ed25519 firstkey".utf8))
        }
        return fixture
    }

    /// Writes connections past the store, so that the store did nothing with them, starts the app and reads them.
    private func seed(_ connections: [Connection], in fixture: AutomationsFixture) async throws {
        let outside = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        for connection in connections { _ = try await outside.saveFromForm(connection, replacing: nil) }
        await fixture.app.start(launchDirectory: nil)
        await fixture.connections.refresh()
    }

    /// Seeds `connections` and waits until this Mac's host told the journal of calls as it stands.
    private func seedReadingCalls(_ connections: [Connection], in fixture: AutomationsFixture) async throws {
        try await seed(connections, in: fixture)
        #expect(await eventually { fixture.connections.callLog.isRead })
    }

    private func scans(_ fixture: AutomationsFixture) -> Int {
        fixture.processes.requests.filter { $0.executable.hasSuffix("ssh-keyscan") }.count
    }

    /// A stdio server that notes each start in a file named after it, says why on stderr and exits with 3.
    private func server(_ name: String, in fixture: AutomationsFixture) -> Connection {
        let script = #"echo started >> "$0"; echo "npx: command not found" >&2; exit 3"#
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

    private func failure(of name: String, in store: ConnectionsStore) -> ConnectionFailure? {
        if case .failed(let failure) = store.testing.states[name] { failure } else { nil }
    }

    // MARK: - Nothing by itself

    @Test("Nothing is tested at the start, on a save, an Allow, a new value or Undo of a delete")
    func nothingByItself() async throws {
        let fixture = try fixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let tracker = server("tracker", in: fixture)

        try await store.save(Self.host, replacing: nil)
        try await store.save(tracker, replacing: nil)
        var moved = Self.host
        moved.kind = .ssh(SSHServer(host: "example.org", port: 2222, user: "deploy", key: .file("~/.ssh/id_ed25519")))
        try await store.save(moved, replacing: Self.host)
        try await store.setValue("value", for: "TOKEN", in: "tracker")
        try await store.delete("prod-logs")
        try await store.undoDelete("prod-logs")
        // A test would scan or start within this time; the start's own reads are done.
        try await Task.sleep(for: .milliseconds(300))

        #expect(scans(fixture) == 0)
        #expect(starts(of: "tracker", in: fixture) == 0)
        #expect(store.testing.states.isEmpty)
        #expect(store.listings.statuses.isEmpty)
        store.stop()
    }

    // MARK: - SSH

    @Test("A test of a host nobody trusted asks first; Cancel ends it as Server not trusted")
    func untrustedHostAsks() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seed([Self.host], in: fixture)

        store.testing.test("prod-logs")
        #expect(store.testing.states["prod-logs"] == .running)
        #expect(await eventually { store.testing.hostQuestions["prod-logs"] != nil })
        #expect(store.testing.states["prod-logs"] == .running)

        store.testing.declineHost(of: "prod-logs")
        #expect(failure(of: "prod-logs", in: store)?.short == "Server not trusted")
        store.stop()
    }

    @Test("Trust tests again and signs in: Connected with the time it took")
    func trustThenConnected() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        store.testing.test("prod-logs")
        #expect(await eventually { store.testing.hostQuestions["prod-logs"] != nil })

        try store.testing.trustHost(of: "prod-logs")

        #expect(await eventually { if case .passed = store.testing.states["prod-logs"] { true } else { false } })
        guard case .passed(let pass) = store.testing.states["prod-logs"] else { return }
        #expect(pass.words.hasPrefix("Connected · "))
        #expect(pass.words.hasSuffix(" s"))
        // Once trusted, the host is not scanned again: ssh checks its key as it signs in.
        #expect(scans(fixture) == 1)
        store.stop()
    }

    @Test("A key ssh refuses as changed asks to trust the key the host shows now, scanned by the trusted type")
    func changedKeyAsks() async throws {
        let fixture = try AutomationsFixture()
        fixture.processes.answer { request in
            if request.executable.hasSuffix("/ssh") {
                let refused =
                    "@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@\r\n"
                    + "Host key verification failed.\r\n"
                return ProcessResult(status: 255, stderr: Data(refused.utf8))
            }
            guard request.executable.hasSuffix("ssh-keyscan") else {
                let line = String(bytes: request.input ?? Data(), encoding: .utf8) ?? ""
                let key = line.split(separator: " ").last.map { $0.trimmingCharacters(in: .newlines) } ?? ""
                return ProcessResult(status: 0, stdout: Data("256 SHA256:\(key) host".utf8))
            }
            return ProcessResult(status: 0, stdout: Data("[example.com]:2222 ssh-ed25519 newkey".utf8))
        }
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        try store.testing.confirmHost([Self.key])

        store.testing.test("prod-logs")

        #expect(await eventually { failure(of: "prod-logs", in: store) != nil })
        #expect(failure(of: "prod-logs", in: store)?.cause == .keyChanged)
        let question = try #require(store.testing.hostQuestions["prod-logs"])
        #expect(question.key.line == "[example.com]:2222 ssh-ed25519 newkey")
        #expect(question.was == "SHA256:firstkey")
        let scanned = fixture.processes.requests.filter { $0.executable.hasSuffix("ssh-keyscan") }
        #expect(scanned.map { $0.arguments.contains("ed25519") } == [true])
        store.stop()
    }

    @Test("A key the server refuses reads Key not accepted, with the user and the key in the box")
    func keyNotAccepted() async throws {
        let refused = ProcessResult(
            status: 255,
            stderr: Data("deploy@example.com: Permission denied (publickey).\r\n".utf8)
        )
        let fixture = try fixture(signIn: refused)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        try store.testing.confirmHost([Self.key])

        store.testing.test("prod-logs")

        #expect(await eventually { failure(of: "prod-logs", in: store) != nil })
        let shown = try #require(failure(of: "prod-logs", in: store))
        #expect(shown.short == "Key not accepted")
        #expect(shown.detail == "Permission denied: deploy can't sign in with ~/.ssh/id_ed25519.")
        store.stop()
    }

    @Test("A host that never answers reads Timed out after 15 s")
    func timedOut() async throws {
        let timedOut = ProcessResult(
            status: 255,
            stderr: Data("ssh: connect to host example.com port 2222: Operation timed out\r\n".utf8)
        )
        let fixture = try fixture(signIn: timedOut)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        try store.testing.confirmHost([Self.key])

        store.testing.test("prod-logs")

        #expect(await eventually { failure(of: "prod-logs", in: store) != nil })
        #expect(failure(of: "prod-logs", in: store)?.short == "Timed out after 15 s")
        #expect(failure(of: "prod-logs", in: store)?.detail == "Timed out: example.com:2222 did not answer in 15 s.")
        store.stop()
    }

    @Test("Forgetting a test under way stops it: its late answer shows nowhere")
    func forgetStopsTheTest() async throws {
        let gate = ScanGate()
        let fixture = try fixture(gate: gate)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        store.testing.test("prod-logs")
        #expect(await eventually { scans(fixture) == 1 })

        store.testing.forget("prod-logs")
        await gate.open()
        try await Task.sleep(for: .milliseconds(200))

        #expect(store.testing.states["prod-logs"] == nil)
        #expect(store.testing.hostQuestions["prod-logs"] == nil)
        store.stop()
    }

    @Test("A rename or a delete under way drops the test: no result for either name")
    func renameAndDeleteDropTheTest() async throws {
        let gate = ScanGate()
        let fixture = try fixture(gate: gate)
        let store = fixture.connections
        try await seed([Self.host], in: fixture)
        store.testing.test("prod-logs")
        #expect(await eventually { scans(fixture) == 1 })

        try await store.rename("prod-logs", to: "edge-logs")
        #expect(store.testing.states.isEmpty)
        store.testing.test("edge-logs")
        #expect(await eventually { scans(fixture) == 2 })
        _ = try await store.delete("edge-logs")
        await gate.open()
        try await Task.sleep(for: .milliseconds(200))

        #expect(store.testing.states.isEmpty)
        #expect(store.testing.hostQuestions.isEmpty)
        store.stop()
    }

    // MARK: - MCP

    @Test("A test of a stdio server that exits reads Exited with code 3, its stderr in the box")
    func serverExited() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seed([server("tracker", in: fixture)], in: fixture)

        store.testing.test("tracker")

        #expect(await eventually { failure(of: "tracker", in: store) != nil })
        let shown = try #require(failure(of: "tracker", in: store))
        #expect(shown.short == "Exited with code 3")
        #expect(shown.output == "npx: command not found")
        #expect(starts(of: "tracker", in: fixture) == 1)
        store.stop()
    }

    @Test("A test of a program that is not there reads Didn't start: <program> not found")
    func programNotFound() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        let missing = Connection(name: "logs", kind: .mcpStdio(MCPStdioServer(command: "no-such-mcp-here")))
        try await seed([missing], in: fixture)

        store.testing.test("logs")

        #expect(await eventually { failure(of: "logs", in: store) != nil })
        #expect(failure(of: "logs", in: store)?.short == "Didn't start: no-such-mcp-here not found")
        store.stop()
    }

    @Test("Listing for the Tools tab asks MCP servers only, only the first time, and is no test")
    func toolsListedOnce() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        let secret = Connection(name: "TELEGRAM_TOKEN", kind: .secret)
        try await seed([server("tracker", in: fixture), Self.host, secret], in: fixture)

        store.listings.listOnce()

        #expect(await eventually { if case .failed = store.listings.statuses["tracker"] { true } else { false } })
        #expect(store.listings.statuses["prod-logs"] == nil)
        #expect(store.listings.statuses["TELEGRAM_TOKEN"] == nil)
        #expect(scans(fixture) == 0)
        #expect(store.testing.states.isEmpty)
        store.listings.listOnce()
        try await Task.sleep(for: .milliseconds(200))
        #expect(starts(of: "tracker", in: fixture) == 1)
        store.stop()
    }

    // MARK: - Calls

    /// The notices of failed calls the app told, wherever they went.
    private func toldCalls(_ fixture: AutomationsFixture) -> [String] {
        let center = fixture.app.noticeCenter
        let all =
            center.history + center.stack(in: .settings)
            + fixture.app.appWindows.windows.flatMap {
                center.stack(in: .project($0.id))
            }
        return all.compactMap { notice in
            if case .automation(.callFailed(let connection, _)) = notice.content { connection } else { nil }
        }
    }

    @Test("A failed call shows in its card until one gets through, and is told once until then")
    func failedCallToldOnce() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seedReadingCalls([Self.host], in: fixture)
        let journal = ConnectionServices.callJournal(of: fixture.support)
        let timedOut = ConnectionFailure.timedOut(
            ConnectionFailure.SSHPlace(user: "deploy", host: "example.com", port: 2222, key: "~/.ssh/id_ed25519"),
            seconds: 15
        )

        await journal.note("prod-logs", failure: timedOut, caller: "claude in shop")
        #expect(await eventually { store.callLog.failed["prod-logs"]?.caller == "claude in shop" })
        #expect(store.callLog.failed["prod-logs"]?.failure == timedOut)
        #expect(toldCalls(fixture) == ["prod-logs"])

        await journal.note("prod-logs", failure: timedOut, caller: "an automation")
        #expect(await eventually { store.callLog.failed["prod-logs"]?.caller == "an automation" })
        #expect(toldCalls(fixture) == ["prod-logs"])

        await journal.note("prod-logs", failure: nil, caller: "claude in shop")
        #expect(await eventually { store.callLog.failed["prod-logs"] == nil })

        await journal.note("prod-logs", failure: timedOut, caller: "claude in shop")
        #expect(await eventually { toldCalls(fixture) == ["prod-logs", "prod-logs"] })
        store.stop()
    }

    @Test("A server's failed call shows as this Mac's, named after the server, told once; a success here ends it")
    func serverCallToldOnce() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seedReadingCalls([Self.host], in: fixture)
        let journal = ConnectionServices.callJournal(of: fixture.support)
        // The journal keeps whole seconds.
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up))
        func call(_ failure: ConnectionFailure?, after seconds: TimeInterval) -> [String: ConnectionCallRecord] {
            ["prod-logs": ConnectionCallRecord(at: start + seconds, failure: failure, caller: "claude in shop")]
        }

        await store.callLog.noteServerCalls(call(.keyChanged, after: 1), on: "HardBox")
        #expect(store.callLog.failed["prod-logs"]?.failure == .keyChanged)
        #expect(store.callLog.failed["prod-logs"]?.caller == "claude in shop on HardBox")
        #expect(toldCalls(fixture) == ["prod-logs"])

        // The same call again, as a snapshot after a reconnect brings it, and the next failure: no second notice.
        await store.callLog.noteServerCalls(call(.keyChanged, after: 1), on: "HardBox")
        await store.callLog.noteServerCalls(call(.keyChanged, after: 2), on: "HardBox")
        #expect(toldCalls(fixture) == ["prod-logs"])
        #expect(store.callLog.failed["prod-logs"]?.failingSince == start + 1)

        // A call that gets through on this Mac ends it, and older news of the server does not bring it back.
        await journal.note("prod-logs", failure: nil, caller: "claude in shop", at: start + 3)
        #expect(await eventually { store.callLog.failed["prod-logs"] == nil })
        await store.callLog.noteServerCalls(call(.keyChanged, after: 2), on: "HardBox")
        #expect(store.callLog.failed["prod-logs"] == nil)

        // The next failure there is told again; one that gets through there ends it.
        await store.callLog.noteServerCalls(call(.keyChanged, after: 4), on: "HardBox")
        #expect(toldCalls(fixture) == ["prod-logs", "prod-logs"])
        await store.callLog.noteServerCalls(call(nil, after: 5), on: "HardBox")
        #expect(store.callLog.failed["prod-logs"] == nil)
        #expect(journal.records()["prod-logs"]?.caller == "claude in shop on HardBox")
        // This Mac's host tells the same calls from its journal: none of them is told again.
        await journal.note("prod-logs", failure: nil, caller: "claude in shop", at: start + 6)
        #expect(await eventually { store.callLog.calls["prod-logs"]?.at == start + 6 })
        #expect(toldCalls(fixture) == ["prod-logs", "prod-logs"])
        store.stop()
    }

    @Test("A server's failure from before the app started shows in its card, with no notice")
    func earlierServerFailureIsNotTold() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seedReadingCalls([Self.host], in: fixture)
        let call = ConnectionCallRecord(at: Date() - 3600, failure: .keyChanged, caller: "an automation")

        await store.callLog.noteServerCalls(["prod-logs": call, "gone": call], on: "HardBox")

        #expect(store.callLog.failed["prod-logs"]?.caller == "an automation on HardBox")
        #expect(store.callLog.failed["gone"] == nil)
        #expect(toldCalls(fixture).isEmpty)
        store.stop()
    }

    @Test("A failure from before the first read shows in its card, with no notice")
    func earlierFailureIsNotTold() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        await ConnectionServices.callJournal(of: fixture.support).note("prod-logs", failure: .keyChanged, caller: nil)

        try await seedReadingCalls([Self.host], in: fixture)

        #expect(await eventually { store.callLog.failed["prod-logs"]?.failure == .keyChanged })
        #expect(toldCalls(fixture).isEmpty)
        store.stop()
    }

    @Test("A test that gets through ends the failed last call, and the next failure is told again")
    func testEndsTheFailedCall() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seedReadingCalls([Self.host], in: fixture)
        try store.testing.confirmHost([Self.key])
        let journal = ConnectionServices.callJournal(of: fixture.support)
        await journal.note("prod-logs", failure: .keyChanged, caller: nil)
        #expect(await eventually { toldCalls(fixture).count == 1 })

        store.testing.test("prod-logs")

        #expect(await eventually { store.callLog.failed["prod-logs"] == nil })
        #expect(journal.records()["prod-logs"]?.failure == nil)
        await journal.note("prod-logs", failure: .keyChanged, caller: nil)
        #expect(await eventually { toldCalls(fixture).count == 2 })
        store.stop()
    }

    @Test("A deleted connection's calls go with it")
    func deleteForgetsCalls() async throws {
        let fixture = try fixture()
        let store = fixture.connections
        try await seedReadingCalls([Self.host], in: fixture)
        let journal = ConnectionServices.callJournal(of: fixture.support)
        await journal.note("prod-logs", failure: .keyChanged, caller: nil)
        #expect(await eventually { store.callLog.failed["prod-logs"] != nil })

        _ = try await store.delete("prod-logs")

        #expect(store.callLog.failed.isEmpty)
        #expect(journal.records().isEmpty)
        store.stop()
    }
}
