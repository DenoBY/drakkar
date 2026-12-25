import DrakkarCore
import DrakkarHostDarwin
import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import OSLog
import Synchronization
import Testing

@testable import DrakkarServices

private let secretValue = "sk-live-do-not-leak-4242"

/// A config on a temporary folder with a Keychain in memory holding `srv/API_KEY`.
private struct Fixture {
    let temp: TempFolder
    let keychain: FakeKeychain
    let config: ConnectionsConfig

    init() throws {
        temp = try TempFolder()
        keychain = FakeKeychain(items: ["srv/API_KEY": secretValue])
        config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: keychain)
    }

    /// How long the client waits for a server unless a test of that wait sets it: under load the fake servers
    /// answer later than any short limit; a hang is the suite's hang guard's to catch.
    static let answerLimit = Duration.seconds(600)

    func client(timeout: Duration = Self.answerLimit) -> MCPClient {
        MCPClient(
            timeout: timeout,
            clientVersion: "9.9",
            environment: { ["PATH": "/usr/bin:/bin", DrakkarEnvironment.token: "drakkar-secret"] },
            directory: temp.url
        )
    }

    /// Saves a stdio server named `srv` that gets the secret in its `API_KEY`.
    func saveStdio(_ behaviour: FakeStdioServer.Behaviour) async throws -> URL {
        let script = try FakeStdioServer.write(behaviour, in: temp.url)
        let server = MCPStdioServer(command: script.path(percentEncoded: false), env: ["API_KEY": "${API_KEY}"])
        _ = try await config.saveFromForm(Connection(name: "srv", kind: .mcpStdio(server)), replacing: nil)
        return script
    }

    /// Saves an HTTP server named `srv` that gets the secret in its `Authorization`.
    func saveHTTP(_ server: FakeHTTPServer) async throws {
        let kind = ConnectionKind.mcpHTTP(
            MCPHTTPServer(url: server.url, headers: ["Authorization": "Bearer ${API_KEY}"])
        )
        _ = try await config.saveFromForm(Connection(name: "srv", kind: kind), replacing: nil)
    }

    func statuses(timeout: Duration = Self.answerLimit) async -> [MCPServerStatus] {
        var seen: [MCPServerStatus] = []
        for await status in config.statuses(ofConnectionNamed: "srv", client: client(timeout: timeout)) {
            seen.append(status)
        }
        return seen
    }

    /// Whether the script started, as it notes the start next to itself.
    var serverStarted: Bool {
        FileManager.default.fileExists(atPath: temp.url.appending(path: "started-pid").path(percentEncoded: false))
    }

    func noted(_ name: String) throws -> String {
        try String(contentsOf: temp.url.appending(path: name), encoding: .utf8)
    }
}

/// Keeps every line logged to it.
private final class KeptLines: LogBackend {
    let records = Mutex<[LogRecord]>([])

    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool { true }

    func write(_ record: LogRecord) {
        records.withLock { $0.append(record) }
    }
}

/// A server that answers `initialize` and `tools/list` in plain JSON.
private func answering(_ request: FakeHTTPServer.Request) -> FakeHTTPServer.Response {
    switch request.method {
    case "initialize":
        return FakeHTTPServer.answer(
            request,
            result:
                #"{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"f","version":"1"}}"#,
            headers: ["Mcp-Session-Id": "session-7"]
        )
    case "tools/list":
        return FakeHTTPServer.answer(request, result: #"{"tools":[{"name":"search","description":"Finds"}]}"#)
    default:
        return FakeHTTPServer.Response(status: 202)
    }
}

private func toolNames(_ status: MCPServerStatus?) -> [String]? {
    guard case .connected(let tools) = status else { return nil }
    return tools.map(\.name)
}

private func reason(_ status: MCPServerStatus?) -> String? {
    guard case .failed(let reason) = status else { return nil }
    return reason
}

@Suite(.hangGuard)
struct ConnectionMCPClientTests {
    // MARK: - Stdio

    @Test func aStdioServerGoesFromConnectingToConnected() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.answers)

        let statuses = await fixture.statuses()

        #expect(statuses.first == .connecting)
        #expect(statuses.count == 2)
        #expect(toolNames(statuses.last) == ["read_logs", "run"])
        guard case .connected(let tools) = statuses.last else { return }
        #expect(tools[0].description == "Reads logs")
        #expect(tools[0].inputSchema == ["type": "object"])
        #expect(tools[1].description.isEmpty)
    }

    @Test func aStdioServerGetsItsSecretAndNothingOfDrakkars() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.answers)

        _ = await fixture.statuses()

        #expect(try fixture.noted("got-api-key") == secretValue)
        #expect(try fixture.noted("got-drakkar-token").isEmpty)
    }

    @Test func toolListsAreReadAcrossPages() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.answersInPages)
        #expect(toolNames(await fixture.statuses().last) == ["first", "second"])
    }

    @Test func aServerThatDiesFailsWithItsLastWordsAndTheSecretHidden() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.dies(stderr: "bad key \(secretValue)"))

        let failure = try #require(reason(await fixture.statuses().last))

        #expect(failure.contains("bad key"))
        #expect(!failure.contains(secretValue))
    }

    @Test func aStoppedServerLogsItsCommandAndStderrWithTheSecretHidden() async throws {
        let fixture = try Fixture()
        let script = try FakeStdioServer.write(
            .dies(stderr: "bad key \(secretValue)"),
            in: try fixture.temp.folder(secretValue)
        )
        let lines = KeptLines()
        let channel = try MCPStdioChannel(
            server: MCPStdioServer(command: script.path(percentEncoded: false)),
            environment: ["PATH": "/usr/bin:/bin"],
            directory: fixture.temp.url,
            secrets: ConnectionSecretSet(values: ["API_KEY": secretValue]),
            processes: SystemProcessRunner(),
            log: DrakkarLog(.automations, backend: lines)
        )

        await #expect(throws: MCPClientError.self) {
            try await channel.request(id: 1, method: "initialize", params: nil)
        }
        await channel.close()

        let logged = lines.records.withLock { $0 }
        #expect(logged.contains { $0.detail?.contains("bad key") == true })
        #expect(!logged.contains { ($0.message + ($0.detail ?? "")).contains(secretValue) })
    }

    @Test func aServerLoggingToStderrWhileNotAskedKeepsRunning() async throws {
        let fixture = try Fixture()
        let script = try FakeStdioServer.write(.chatters, in: fixture.temp.url)
        let channel = try MCPStdioChannel(
            server: MCPStdioServer(command: script.path(percentEncoded: false)),
            environment: ["PATH": "/usr/bin:/bin"],
            directory: fixture.temp.url,
            secrets: ConnectionSecretSet(values: [:]),
            processes: SystemProcessRunner(),
            relayLimit: 4
        )
        #expect(await eventually { (try? fixture.noted("chattered")) != nil })

        let answer = try await channel.request(id: 1, method: "initialize", params: nil)
        #expect(answer.objectValue?["serverInfo"] != nil)
        await channel.close()
    }

    @Test func aServerWritingMoreThanIsReadIsStoppedAndSaysSo() async throws {
        let fixture = try Fixture()
        let script = try FakeStdioServer.write(.floods, in: fixture.temp.url)
        let channel = try MCPStdioChannel(
            server: MCPStdioServer(command: script.path(percentEncoded: false)),
            environment: ["PATH": "/usr/bin:/bin"],
            directory: fixture.temp.url,
            secrets: ConnectionSecretSet(values: [:]),
            processes: SystemProcessRunner(),
            relayLimit: 4
        )
        #expect(await eventually { (try? fixture.noted("started-pid")).flatMap { Int32($0) } != nil })
        let pid = try #require(Int32(try fixture.noted("started-pid")))

        #expect(await eventually { kill(pid, 0) != 0 })

        await #expect(throws: MCPClientError.failed("The server wrote more than Drakkar asked for, and was stopped.")) {
            try await channel.request(id: 1, method: "initialize", params: nil)
        }
        await channel.close()
    }

    @Test func aMissingProgramIsNamedWithTheSecretHidden() async throws {
        do {
            _ = try MCPStdioChannel(
                server: MCPStdioServer(command: "/no/such/\(secretValue)/server"),
                environment: ["PATH": "/usr/bin:/bin"],
                directory: FileManager.default.temporaryDirectory,
                secrets: ConnectionSecretSet(values: ["API_KEY": secretValue]),
                processes: SystemProcessRunner()
            )
            Issue.record("A missing program started")
        } catch {
            #expect(error.text.contains("/no/such/"))
            #expect(!error.text.contains(secretValue))
        }
    }

    @Test(arguments: [
        MCPClientError.notFound(program: "/opt/\(secretValue)/server"),
        .couldNotStart(program: "/opt/\(secretValue)/server"),
    ])
    func aProgramThatDidNotStartHidesTheSecretInItsFailure(error: MCPClientError) {
        let failure = error.failure(
            of: .mcpStdio(MCPStdioServer(command: "server")),
            hiding: ConnectionSecretSet(values: ["API_KEY": secretValue])
        )

        #expect(failure.detail.contains("/opt/"))
        #expect(!failure.detail.contains(secretValue))
        #expect(!failure.short.contains(secretValue))
        #expect(!error.hiding([secretValue]).text.contains(secretValue))
    }

    @Test(arguments: [
        MCPClientError.needsSignIn(nil),
        .notFound(program: "/opt/server"),
        .couldNotStart(program: "/opt/server"),
        .timedOut(seconds: 30),
        .refused("initialize", RPCResponseError(code: -32601, message: "unknown method")),
        .refused("tools/list", RPCResponseError(code: -32603, message: "broken")),
    ])
    func anErrorReadsAsTheDetailOfItsFailure(error: MCPClientError) {
        let server = ConnectionKind.mcpStdio(MCPStdioServer(command: "server"))
        let failure = error.failure(of: server, hiding: ConnectionSecretSet(values: [:]))

        #expect(error.text == failure.detail)
    }

    @Test func aServerThatRefusesFailsWithItsWordsAndTheSecretHidden() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.refusesInitialize(message: "no \(secretValue)"))

        let failure = try #require(reason(await fixture.statuses().last))

        #expect(failure.contains("initialize"))
        #expect(!failure.contains(secretValue))
    }

    @Test func aSilentServerTimesOutAndIsStopped() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.silent)

        let failure = try #require(reason(await fixture.statuses(timeout: .seconds(1)).last))

        #expect(failure.contains("within 1 s."))
        // Under load a second can pass before the script's first line: then it was stopped before it noted anything.
        guard let noted = try? fixture.noted("started-pid"), let pid = Int32(noted) else { return }
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test func aCancelledTestStopsTheServerAndSaysNoTimeOut() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.silent)
        let resolved = try await fixture.config.resolved(named: "srv")
        let testing = Task { await fixture.client().test(resolved) }
        #expect(await eventually { (try? fixture.noted("started-pid")).flatMap { Int32($0) } != nil })
        let pid = try #require(Int32(try fixture.noted("started-pid")))

        testing.cancel()

        guard case .failure(let failure) = await testing.value else {
            Issue.record("A silent server gave tools")
            return
        }
        #expect(failure.cause != .noAnswer(seconds: 600))
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test func aMissingProgramFailsWithAReason() async throws {
        let fixture = try Fixture()
        let server = MCPStdioServer(command: "no-such-program-here")
        _ = try await fixture.config.saveFromForm(Connection(name: "srv", kind: .mcpStdio(server)), replacing: nil)

        #expect(try #require(reason(await fixture.statuses().last)).contains("no-such-program-here"))
    }

    @Test func aConfigThatWaitsForAllowIsNotStarted() async throws {
        let fixture = try Fixture()
        let script = try FakeStdioServer.write(.answers, in: fixture.temp.url)
        let server = MCPStdioServer(command: script.path(percentEncoded: false), env: ["API_KEY": "${API_KEY}"])
        try await fixture.config.editFile(Connection(name: "srv", kind: .mcpStdio(server)))

        let statuses = await fixture.statuses()

        #expect(statuses.first == .connecting)
        #expect(try #require(reason(statuses.last)).contains("waits for Allow"))
        #expect(!fixture.serverStarted)
        #expect(fixture.keychain.reads.isEmpty)
    }

    @Test func aChangedConfigStartsTheLastAllowedVersion() async throws {
        let fixture = try Fixture()
        _ = try await fixture.saveStdio(.answers)
        let changed = MCPStdioServer(command: "no-such-program-here")
        try await fixture.config.editFile(Connection(name: "srv", kind: .mcpStdio(changed)))

        #expect(toolNames(await fixture.statuses().last) == ["read_logs", "run"])
    }

    @Test func aSecretWithoutAValueFailsNamingIt() async throws {
        let fixture = try Fixture()
        let server = MCPStdioServer(command: "c", env: ["X": "${MISSING}"])
        _ = try await fixture.config.saveFromForm(Connection(name: "srv", kind: .mcpStdio(server)), replacing: nil)

        #expect(try #require(reason(await fixture.statuses().last)).contains("MISSING"))
    }

    @Test func aPlainSecretIsNotAServer() async throws {
        let fixture = try Fixture()
        let resolved = ResolvedConnection(
            connection: Connection(name: "KEY", kind: .secret),
            secrets: ConnectionSecretSet(values: ["KEY": "v"]),
            sendsKey: false
        )
        #expect(reason(await fixture.client().check(resolved)) != nil)
    }

    // MARK: - HTTP

    @Test func anHTTPServerConnectsWithItsHeadersAndSession() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer(handler: answering)
        try await fixture.saveHTTP(server)

        let statuses = await fixture.statuses()

        #expect(statuses.first == .connecting)
        #expect(toolNames(statuses.last) == ["search"])
        let requests = server.requests
        #expect(requests.map(\.method) == ["initialize", "notifications/initialized", "tools/list"])
        #expect(requests.allSatisfy { $0.headers["authorization"] == "Bearer \(secretValue)" })
        #expect(requests.first?.headers["mcp-session-id"] == nil)
        #expect(requests.last?.headers["mcp-session-id"] == "session-7")
        #expect(requests.last?.headers["mcp-protocol-version"] == "2025-06-18")
        #expect(requests.first?.json?["params"]?["clientInfo"]?["version"]?.stringValue == "9.9")
    }

    @Test func anHTTPServerMayAnswerInAnEventStream() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { request in
            let plain = answering(request)
            guard request.id != nil else { return plain }
            return FakeHTTPServer.Response(
                headers: ["Content-Type": "text/event-stream", "Mcp-Session-Id": "s"],
                body:
                    "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\ndata: \(plain.body)\n\n"
            )
        }
        try await fixture.saveHTTP(server)

        #expect(toolNames(await fixture.statuses().last) == ["search"])
    }

    @Test func a401OnTheFirstRequestNeedsSignIn() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { _ in FakeHTTPServer.Response(status: 401) }
        try await fixture.saveHTTP(server)

        let statuses = await fixture.statuses()

        #expect(statuses == [.connecting, .needsSignIn])
    }

    @Test func a401LaterNeedsSignInToo() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { request in
            request.method == "tools/list" ? FakeHTTPServer.Response(status: 401) : answering(request)
        }
        try await fixture.saveHTTP(server)

        #expect(await fixture.statuses().last == .needsSignIn)
    }

    @Test func anotherHTTPErrorFailsWithItsCode() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { _ in FakeHTTPServer.Response(status: 503) }
        try await fixture.saveHTTP(server)

        #expect(try #require(reason(await fixture.statuses().last)).contains("503"))
    }

    @Test func aRedirectDoesNotCarryTheSecretElsewhere() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { request in
            guard request.path == "/mcp" else { return answering(request) }
            return FakeHTTPServer.Response(status: 307, headers: ["Location": "/elsewhere"])
        }
        try await fixture.saveHTTP(server)

        #expect(try #require(reason(await fixture.statuses().last)).contains("redirects"))
        #expect(server.requests.map(\.path) == ["/mcp"])
    }

    /// What the user's test of `srv` says in a few words.
    private func testWords(_ fixture: Fixture, timeout: Duration = Fixture.answerLimit) async throws -> String {
        let resolved = try await fixture.config.resolved(named: "srv")
        switch await fixture.client(timeout: timeout).test(resolved) {
        case .success(let tools): return "Started · \(tools.count)"
        case .failure(let failure): return failure.short
        }
    }

    @Test func aTestSaysWhatTheServerDidInAFewWords() async throws {
        let silent = try Fixture()
        _ = try await silent.saveStdio(.silent)
        #expect(try await testWords(silent, timeout: .seconds(1)) == "No answer in 1 s")

        let missing = try Fixture()
        let server = MCPStdioServer(command: "no-such-program-here")
        _ = try await missing.config.saveFromForm(Connection(name: "srv", kind: .mcpStdio(server)), replacing: nil)
        #expect(try await testWords(missing) == "Didn't start: no-such-program-here not found")

        // Each server is kept for as long as its test: one let go stops listening.
        let signIn = try Fixture()
        let asks = try await FakeHTTPServer { _ in FakeHTTPServer.Response(status: 401) }
        let open = Connection(name: "srv", kind: .mcpHTTP(MCPHTTPServer(url: asks.url)))
        _ = try await signIn.config.saveFromForm(open, replacing: nil)
        #expect(try await testWords(signIn) == "Needs sign-in")

        let keyed = try Fixture()
        try await keyed.saveHTTP(asks)
        #expect(try await testWords(keyed) == "Key not accepted")

        let notMCP = try Fixture()
        let page = try await FakeHTTPServer { _ in FakeHTTPServer.Response(status: 404) }
        try await notMCP.saveHTTP(page)
        #expect(try await testWords(notMCP) == "Not an MCP server")

        let refuses = try Fixture()
        _ = try await refuses.saveStdio(.refusesInitialize(message: "no such method"))
        #expect(try await testWords(refuses) == "Not an MCP server")

        let dies = try Fixture()
        _ = try await dies.saveStdio(.dies(stderr: "npx: command not found"))
        #expect(try await testWords(dies) == "Exited with code 3")

        let answers = try Fixture()
        let listing = try await FakeHTTPServer(handler: answering)
        try await answers.saveHTTP(listing)
        #expect(try await testWords(answers) == "Started · 1")
        withExtendedLifetime((asks, page, listing)) {}
    }

    @Test func anHTTPServerThatNeverAnswersTimesOut() async throws {
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { _ in nil }
        try await fixture.saveHTTP(server)

        #expect(try #require(reason(await fixture.statuses(timeout: .seconds(1)).last)).contains("within 1 s."))
    }

    @Test func nobodyListeningFailsWithAReason() async throws {
        let fixture = try Fixture()
        let port: UInt16
        do {
            // A port just freed: nothing listens on it now.
            let server = try await FakeHTTPServer { _ in nil }
            port = server.port
        }
        let kind = ConnectionKind.mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:\(port)/mcp"))
        _ = try await fixture.config.saveFromForm(Connection(name: "srv", kind: kind), replacing: nil)

        #expect(reason(await fixture.statuses(timeout: .seconds(10)).last) != nil)
    }

    // MARK: - Secrets stay in Keychain

    @Test(.replacesLogBackend) func aSecretReachesNeitherAFileNorALogNorAPrintout() async throws {
        let started = Date.now
        // What the app logs reaches the system log through the backend its composition root installs.
        LogBackends.install(DarwinLogBackend(file: nil))
        let fixture = try Fixture()
        let server = try await FakeHTTPServer { request in
            request.method == "initialize" ? answering(request) : FakeHTTPServer.Response(status: 401)
        }
        try await fixture.saveHTTP(server)

        // Everything that touches the value, failures included.
        try await fixture.config.secrets.set(secretValue, for: "API_KEY", in: "srv")
        let resolved = try await fixture.config.resolved(named: "srv")
        let statuses = await fixture.statuses()
        try await fixture.config.editFile(Connection(name: "other", kind: .mcpHTTP(MCPHTTPServer(url: server.url))))
        try "broken".write(
            to: fixture.temp.url.appending(path: ConnectionsConfig.allowedFileName),
            atomically: true,
            encoding: .utf8
        )
        _ = try? await fixture.config.resolved(named: "srv")

        #expect(fixture.keychain.items["srv/API_KEY"] == secretValue)

        let files = try FileManager.default.contentsOfDirectory(at: fixture.temp.url, includingPropertiesForKeys: nil)
        #expect(files.count >= 2)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains(secretValue), "in \(file.lastPathComponent)")
        }
        let live = try String(
            contentsOf: fixture.temp.url.appending(path: ConnectionsConfig.fileName),
            encoding: .utf8
        )
        #expect(live.contains("${API_KEY}"))

        var printouts = [
            String(describing: resolved), String(reflecting: resolved), String(describing: resolved.connection),
            String(reflecting: resolved.connection), String(describing: resolved.secrets),
            String(reflecting: resolved.secrets), String(describing: statuses),
        ]
        var dumped = ""
        dump(resolved, to: &dumped)
        printouts.append(dumped)
        for printout in printouts {
            #expect(!printout.contains(secretValue))
        }

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(at: store.position(date: started))
        let messages = entries.compactMap { $0 as? OSLogEntryLog }.filter { $0.subsystem == "dev.drakkar" }
        #expect(messages.contains { $0.category == "automations" })
        #expect(!messages.contains { $0.composedMessage.contains(secretValue) })
    }

    @Test func enteredValuesAreRefusedWhenTheyCannotBeSaved() async throws {
        let fixture = try Fixture()
        await #expect(throws: ConnectionSecretError.invalidName("not a name")) {
            try await fixture.config.secrets.set("v", for: "not a name", in: "srv")
        }
        await #expect(throws: ConnectionSecretError.emptyValue("KEY")) {
            try await fixture.config.secrets.set("", for: "KEY", in: "srv")
        }
        #expect(try await fixture.config.secrets.hasValue("API_KEY", in: "srv"))
        #expect(try await !fixture.config.secrets.hasValue("API_KEY", in: "other"))
        // Checking for a value does not read it.
        #expect(fixture.keychain.reads.isEmpty)
    }
}
