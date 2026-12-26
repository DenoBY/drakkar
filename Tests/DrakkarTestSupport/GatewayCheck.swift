import DrakkarLocalFiles
import DrakkarModel
import Foundation
import Testing

/// What the gateway of connections of every machine does the same: the tests of the Mac's and of a server's build run
/// each check on their own ``GatewayMachine``.
package struct GatewayCheck: Sendable, CustomTestStringConvertible {
    private static let site = "/srv/site"
    private static let agent = ConnectionCaller.agent(.project(site))
    private static let secret = "k-one"

    package let testDescription: String
    private let body: @Sendable (any GatewayMachine) async throws -> Void

    package static let all = withoutHTTP + http

    private static let withoutHTTP = [
        GatewayCheck("an agent reaches what is bound to its project", agentReach),
        GatewayCheck("an automation reaches the tools it turned on", automationReach),
        GatewayCheck("a plain secret is no server", plainSecret),
        GatewayCheck("tools are read across pages", pages),
        GatewayCheck("calls of one server wait in turn", queue),
        GatewayCheck("a call past its limit fails and stops the server", limit),
        GatewayCheck("an idle server stops") { try await idle($0) { _ = await $0.call("echo") } },
        GatewayCheck("a server only listed stops when idle too") {
            try await idle($0) { _ = try await $0.gateway.listedTools(of: "srv") }
        },
        GatewayCheck("a server that died starts again", restart),
        GatewayCheck("a server starts again with a new value", newValue),
        GatewayCheck("a cancelled call tells nothing of the server", cancelledCall),
        GatewayCheck("a call cancelled in the queue leaves the server alone", cancelledWait),
        GatewayCheck("a server that refuses a call is kept; only its own error is the connection's failure", refused),
        GatewayCheck("a stopped gateway starts nothing", stopped),
        GatewayCheck("a stop ends a server in its start", stoppedAtStart),
        GatewayCheck("a stop ends a server in a call", stoppedInACall),
        GatewayCheck("a stdio server gets the machine's proxy, and starts again with a changed one", changedProxy),
        GatewayCheck("a server that prints the proxy's password shows none", hiddenProxyPassword),
        GatewayCheck("a stop while the proxy is read starts nothing", stoppedAtProxy),
        GatewayCheck("an SSH host offers its tools", sshTools),
        GatewayCheck("an SSH failure is told apart from the command's", sshFailures),
    ]

    package static let http = [
        GatewayCheck("a 401 of a server with a key refused the key", keyRefused),
        GatewayCheck("a 401 of a server without a key needs a sign-in", needsSignIn),
        GatewayCheck("an HTTP error is told by its code", httpError),
        GatewayCheck("a 403 sends the user to the proxy and the key, not to the address", forbidden),
        GatewayCheck("an event stream is answered", eventStream),
        GatewayCheck("a failure shows no value", hiddenValues),
    ]

    /// Over a server that also plays the proxy: the machine's own transport, not a fake `curl`.
    package static let proxied = [
        GatewayCheck("a server is asked through the proxy, signed in to, one on loopback straight", throughProxy),
        GatewayCheck("a proxy that refuses the password is named, not the server", proxyRefusedSignIn),
    ]

    private init(_ name: String, _ body: @escaping @Sendable (any GatewayMachine) async throws -> Void) {
        testDescription = name
        self.body = body
    }

    package func run(on machine: any GatewayMachine) async throws {
        try await body(machine)
    }

    // MARK: - The bench

    private struct Bench: Sendable {
        let temp: TempFolder
        let script: GatewayServerScript
        let stand: GatewayStand
        let proxy: CurrentProxy

        var gateway: MachineConnectionGateway { stand.gateway }

        init(
            _ machine: any GatewayMachine,
            callLimit: Duration = .seconds(600),
            idleLimit: Duration = .seconds(600),
            ssh: any ProcessRunner = SSHAnswers(),
            proxy: CurrentProxy = CurrentProxy(),
            http: @escaping @Sendable (GatewaySetup.HTTPAsk) -> GatewaySetup.HTTPReply = { _ in .init(status: 404) }
        ) async throws {
            self.proxy = proxy
            temp = try TempFolder()
            script = try GatewayServerScript(in: temp)
            stand = try await machine.stand(
                GatewaySetup(
                    folder: try temp.folder("machine"),
                    callLimit: callLimit,
                    idleLimit: idleLimit,
                    ssh: ssh,
                    proxy: { await proxy.read() },
                    http: http
                )
            )
            try await saveServer()
        }

        func saveServer(value: String = secret) async throws {
            try await saveStdio("srv", command: script.script.path(percentEncoded: false), value: value)
        }

        func saveStdio(_ name: String, command: String, value: String) async throws {
            let server = MCPStdioServer(command: command, env: ["KEY": "${KEY}"])
            try await save(Connection(name: name, kind: .mcpStdio(server)), ["KEY": value])
        }

        func saveHTTP(path: String = "", headers: [String: String] = [:], values: [String: String] = [:]) async throws {
            let server = MCPHTTPServer(url: stand.address + path, headers: headers)
            try await save(Connection(name: "web", kind: .mcpHTTP(server)), values)
        }

        func save(_ connection: Connection, _ values: [String: String]) async throws {
            try await stand.save(connection, values, ConnectionBinding(projects: [site]))
        }

        func saveHost() async throws {
            let server = SSHServer(host: "app.example", user: "deploy", key: .file("/keys/app"))
            try await save(Connection(name: "app", kind: .ssh(server)), [:])
        }

        func call(
            _ tool: String,
            of connection: String = "srv",
            _ arguments: [String: JSONValue] = [:],
            as caller: ConnectionCaller = agent
        ) async -> MCPToolResult {
            await gateway.call(connection, tool: tool, arguments: arguments, for: caller)
        }

        func failure(of connection: String) -> ConnectionFailure? {
            stand.journal.records()[connection]?.failure
        }
    }

    private actor CurrentProxy {
        private var value: AgentProxy?
        private var isHeld = false
        private var readers: [CheckedContinuation<Void, Never>] = []

        var waiting: Int { readers.count }

        func set(_ proxy: AgentProxy?) {
            value = proxy
        }

        func hold() {
            isHeld = true
        }

        func letGo() {
            isHeld = false
            for reader in readers { reader.resume() }
            readers = []
        }

        func read() async -> AgentProxy? {
            if isHeld { await withCheckedContinuation { readers.append($0) } }
            return value
        }
    }

    // MARK: - Who reaches what

    private static func agentReach(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        let other = await bench.call("echo", as: .agent(.project("/srv/other")))
        #expect(other == .error("srv is not one of this project's connections: connection_list shows them."))
        let nowhere = await bench.call("echo", of: "none", as: .agent(.scratch))
        #expect(nowhere == .error("There is no connection none here."))
        #expect(bench.script.pids.isEmpty)
        #expect(bench.stand.journal.records().isEmpty)

        let answer = await bench.call("echo")
        #expect(!answer.isError)
        #expect(answer.text.hasPrefix("key \(secret) from "))
        #expect(await bench.call("echo", as: .agent(.scratch)) == answer)
        #expect(await bench.call("echo", as: .agent(.project(site + "/"), kind: .claude)) == answer)
        let record = try #require(bench.stand.journal.records()["srv"])
        #expect(record.failure == nil)
        #expect(record.caller == "\(AgentKind.claude.displayName) in site")
        await bench.gateway.stopAll()
    }

    private static func automationReach(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        let off = await bench.call("echo", as: .automation(tools: ["other.echo"]))
        #expect(off == .error("srv is not turned on for this automation: connection_list shows them."))
        let otherTool = await bench.call("hold", as: .automation(tools: ["srv.echo"]))
        #expect(otherTool.text.hasPrefix("srv.hold is not turned on for this automation"))
        let gone = await bench.call("echo", of: "gone", as: .automation(tools: ["gone.echo"]))
        #expect(gone == .error("There is no connection gone. Add it in Settings > Connections."))
        #expect(bench.script.pids.isEmpty)

        let automation = ConnectionCaller.automation(tools: ["srv.echo"])
        #expect(!(await bench.call("echo", as: automation)).isError)
        #expect(try await bench.gateway.tools(of: "srv", for: automation).map(\.name) == ["echo"])
        #expect(bench.stand.journal.records()["srv"]?.caller == "an automation")
        await bench.gateway.stopAll()
    }

    private static func plainSecret(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        try await bench.save(Connection(name: "ZABBIX_TOKEN", kind: .secret), ["ZABBIX_TOKEN": "z"])
        let answer = await bench.call("x", of: "ZABBIX_TOKEN")
        #expect(answer.isError)
        #expect(answer.text.hasSuffix("it is in your environment as $ZABBIX_TOKEN."))
        #expect(try await bench.gateway.listedTools(of: "ZABBIX_TOKEN").isEmpty)
    }

    // MARK: - The server kept

    private static func pages(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        let tools = try await bench.gateway.tools(of: "srv", for: agent)
        #expect(tools.map(\.name) == ["echo", "hold"])
        #expect(tools.first?.description == "Echoes")
        await bench.gateway.stopAll()
    }

    private static func queue(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        async let held = bench.call("hold")
        #expect(await eventually { bench.script.calls == ["hold"] })
        async let next = bench.call("echo")
        #expect(await eventually { await bench.gateway.callsWaiting(for: "srv") == 1 })
        #expect(bench.script.calls == ["hold"])

        try bench.script.letGo()
        let pid = try #require(bench.script.pids.first)
        #expect(await held == MCPToolResult(text: "held by \(pid)"))
        #expect(await next == MCPToolResult(text: "key \(secret) from \(pid)"))
        #expect(bench.script.calls == ["hold", "echo"])
        #expect(bench.script.pids.count == 1)
        await bench.gateway.stopAll()
    }

    private static func limit(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine, callLimit: .seconds(1))
        let answer = await bench.call("mute")
        #expect(answer == .error("The server did not answer within 1 s."))
        #expect(bench.failure(of: "srv") == .noAnswer(seconds: 1, fix: ConnectionFailure.stdioServerFix))
        #expect(await bench.gateway.running.isEmpty)
        #expect(bench.script.pids.allSatisfy(bench.script.isGone))
    }

    private static func idle(_ machine: any GatewayMachine, after use: @Sendable (Bench) async throws -> Void)
        async throws
    {
        let bench = try await Bench(machine, idleLimit: .milliseconds(400))
        try await use(bench)
        let pid = try #require(bench.script.pids.first)
        #expect(await eventually { await bench.gateway.running.isEmpty })
        #expect(await eventually { bench.script.isGone(pid) })
        #expect(bench.stand.journal.records()["srv"]?.failure == nil)
    }

    private static func restart(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        let died = await bench.call("die")
        #expect(died == .error("The server stopped: lost\n••••"))
        #expect(bench.failure(of: "srv") == .serverStopped(code: 3, output: "lost\n••••"))

        #expect(!(await bench.call("echo")).isError)
        #expect(bench.script.pids.count == 2)
        #expect(bench.stand.journal.records()["srv"]?.failure == nil)
        await bench.gateway.stopAll()
    }

    private static func newValue(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        let first = await bench.call("echo")
        #expect(await bench.call("echo") == first)
        #expect(bench.script.pids.count == 1)

        try await bench.saveServer(value: "k-two")
        #expect(await bench.call("echo").text.hasPrefix("key k-two from "))
        #expect(bench.script.pids.count == 2)
        #expect(await bench.gateway.running == ["srv"])
        await bench.gateway.stopAll()
    }

    private static func cancelledCall(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        let call = Task { await bench.call("mute") }
        #expect(await eventually { bench.script.calls == ["mute"] })
        call.cancel()
        #expect(await call.value == .error(ConnectionCallTool.stoppedWords))
        #expect(bench.stand.journal.records().isEmpty)
        #expect(!(await bench.call("echo")).isError)
        await bench.gateway.stopAll()
    }

    private static func cancelledWait(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        async let held = bench.call("hold")
        #expect(await eventually { bench.script.calls == ["hold"] })
        let waiting = Task { await bench.call("echo") }
        #expect(await eventually { await bench.gateway.callsWaiting(for: "srv") == 1 })
        waiting.cancel()
        #expect(await waiting.value == .error(ConnectionCallTool.stoppedWords))

        try bench.script.letGo()
        #expect(!(await held).isError)
        #expect(!(await bench.call("echo")).isError)
        #expect(bench.script.calls == ["hold", "echo"])
        #expect(bench.script.pids.count == 1)
        await bench.gateway.stopAll()
    }

    private static func stopped(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        _ = await bench.call("echo")
        let pid = try #require(bench.script.pids.first)
        await bench.gateway.stopAll()
        #expect(bench.script.isGone(pid))
        let late = await bench.call("echo")
        #expect(late.isError)
        #expect(late.text.hasSuffix("is stopping: srv does not start."))
        #expect(bench.script.pids == [pid])
        #expect(bench.failure(of: "srv") == nil)
    }

    private static func stoppedAtStart(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        try bench.script.leaveInitializeUnanswered()
        async let starting = bench.call("echo")
        #expect(await eventually { bench.script.calls == ["initialize"] })
        try await stopsUnderACall(bench)
        #expect(await starting.text.hasSuffix("is stopping: srv does not start."))
    }

    private static func stoppedInACall(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        async let called = bench.call("mute")
        #expect(await eventually { bench.script.calls == ["mute"] })
        try await stopsUnderACall(bench)
        #expect(await called == .error(ConnectionCallTool.stoppedWords))
    }

    private static func stopsUnderACall(_ bench: Bench) async throws {
        let pid = try #require(bench.script.pids.first)
        await bench.gateway.stopAll()
        #expect(bench.script.isGone(pid))
        #expect(await bench.gateway.running.isEmpty)
        #expect(bench.stand.journal.records().isEmpty)
    }

    private static func refused(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        #expect(await bench.call("broken") == .error("The server refused tools/call: down"))
        #expect(bench.failure(of: "srv")?.detail == "The server refused tools/call: down")
        #expect(await bench.call("refuse") == .error("The server refused tools/call: bad"))
        #expect(bench.stand.journal.records()["srv"] != nil)
        #expect(bench.failure(of: "srv") == nil)
        #expect(!(await bench.call("echo")).isError)
        #expect(bench.script.pids.count == 1)
        await bench.gateway.stopAll()
    }

    // MARK: - The proxy

    private static func proxy(at address: String, password: String = "p@ss") -> AgentProxy {
        AgentProxy(address: address, user: "me", password: password)
    }

    private static func changedProxy(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        #expect(await bench.call("proxy") == MCPToolResult(text: ""))
        await bench.proxy.set(proxy(at: "http://one.example:3128"))
        #expect(await bench.call("proxy") == MCPToolResult(text: "http://me:p%40ss@one.example:3128"))
        _ = await bench.call("echo")
        #expect(bench.script.pids.count == 2)
        await bench.proxy.set(proxy(at: "http://two.example:3128"))
        #expect(await bench.call("proxy") == MCPToolResult(text: "http://me:p%40ss@two.example:3128"))
        #expect(bench.script.pids.count == 3)
        await bench.gateway.stopAll()
    }

    private static func hiddenProxyPassword(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        await bench.proxy.set(proxy(at: "http://one.example:3128"))
        let output = "lost http://me:••••@one.example:3128"
        #expect(await bench.call("leak") == .error("The server stopped: \(output)"))
        #expect(bench.failure(of: "srv") == .serverStopped(code: 3, output: output))
        await bench.gateway.stopAll()
    }

    private static func stoppedAtProxy(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        await bench.proxy.hold()
        async let starting = bench.call("echo")
        #expect(await eventually { await bench.proxy.waiting == 1 })
        await bench.gateway.stopAll()
        await bench.proxy.letGo()
        #expect(await starting.text.hasSuffix("is stopping: srv does not start."))
        #expect(bench.script.pids.isEmpty)
        #expect(bench.stand.journal.records().isEmpty)
    }

    private static func throughProxy(_ machine: any GatewayMachine) async throws {
        let remote = "http://mcp.example.test/mcp"
        let signIn = "Basic " + Data("me:p@ss".utf8).base64EncodedString()
        let bench = try await Bench(machine) { ask in
            guard ask.message?["id"] != nil else { return .init(status: 202) }
            let isProxied = ask.target == remote && ask.proxyAuthorization == signIn
            let way = isProxied ? "proxied" : ask.proxyAuthorization == nil ? "straight" : "lost"
            let body = http(ask, result: #"{"content":[{"type":"text","text":"\#(way)"}]}"#)
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: body)
        }
        await bench.proxy.set(proxy(at: String(bench.stand.address.dropLast("/mcp".count))))
        try await bench.save(Connection(name: "far", kind: .mcpHTTP(MCPHTTPServer(url: remote))), [:])
        try await bench.saveHTTP()
        #expect(await bench.call("search", of: "far") == MCPToolResult(text: "proxied"))
        #expect(await bench.call("search", of: "web") == MCPToolResult(text: "straight"))
        await bench.gateway.stopAll()
    }

    private static func proxyRefusedSignIn(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { _ in
            .init(status: 407, headers: ["Proxy-Authenticate": "Basic realm=\"p\""])
        }
        let proxy = proxy(at: String(bench.stand.address.dropLast("/mcp".count)), password: "old")
        await bench.proxy.set(proxy)
        let failure = ConnectionFailure.notReached(
            through: proxy.endpoint,
            reason: ConnectionFailure.proxyRefusedSignIn
        )
        for (name, url) in [("plain", "http://mcp.example.test/mcp"), ("tunnel", "https://mcp.example.test/mcp")] {
            try await bench.save(Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: url))), [:])
            #expect(await bench.call("search", of: name) == .error(failure.detail), "\(name)")
            #expect(bench.failure(of: name) == failure, "\(name)")
        }
        await bench.gateway.stopAll()
    }

    // MARK: - HTTP

    private static func keyRefused(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { _ in .init(status: 401) }
        try await bench.saveHTTP(headers: ["X-Api-Key": "${API_KEY}"], values: ["API_KEY": "old-key"])
        #expect(await bench.call("search", of: "web") == .error(ConnectionFailure.keyNotAcceptedWords))
        #expect(bench.failure(of: "web") == .keyNotAccepted)
        await bench.gateway.stopAll()
    }

    private static func needsSignIn(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { _ in .init(status: 401) }
        try await bench.saveHTTP(path: "?org=${ORG}", values: ["ORG": "acme"])
        #expect(await bench.call("search", of: "web") == .error(ConnectionFailure.needsSignInWords))
        #expect(bench.failure(of: "web") == .needsSignIn)
        await bench.gateway.stopAll()
    }

    private static func httpError(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { _ in .init(status: 503, body: "busy") }
        try await bench.saveHTTP()
        #expect(await bench.call("search", of: "web") == .error("The server answered with HTTP 503."))
        #expect(bench.failure(of: "web")?.fix == ConnectionFailure.httpServerFix)
        await bench.gateway.stopAll()
    }

    private static func forbidden(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { _ in .init(status: 403, body: "Sorry, you have been blocked") }
        try await bench.saveHTTP()
        #expect(await bench.call("search", of: "web") == .error("The server refused the request (HTTP 403)."))
        #expect(bench.failure(of: "web") == .forbidden)
        await bench.gateway.stopAll()
    }

    private static func eventStream(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { ask in
            guard ask.message?["id"] != nil else { return .init(status: 202) }
            let answer = http(ask, result: #"{"content":[{"type":"text","text":"found"}]}"#)
            return .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                body: "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\ndata: \(answer)\n\n"
            )
        }
        try await bench.saveHTTP()
        #expect(await bench.call("search", of: "web") == MCPToolResult(text: "found"))
        await bench.gateway.stopAll()
    }

    private static func http(_ ask: GatewaySetup.HTTPAsk, result: String) -> String {
        "{\"jsonrpc\":\"2.0\",\"id\":\(ask.message?["id"]?.intValue ?? 0),\"result\":\(result)}"
    }

    // MARK: - Values

    private static func hiddenValues(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine) { ask in
            let id = ask.message?["id"]?.intValue ?? 0
            let words = "no entry for \(ask.authorization ?? "")"
            return .init(
                status: 200,
                body: "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-1,\"message\":\"\(words)\"}}"
            )
        }
        // A value of more lines than the end of stderr that is told.
        let lines = ["line-1", "line-2", "line-3", "line-4"]
        try await bench.saveServer(value: lines.joined(separator: "\n"))
        try await bench.saveStdio("missing", command: "/no/such/${KEY}/server", value: "m-secret")
        try await bench.saveHTTP(headers: ["Authorization": "Bearer ${API_KEY}"], values: ["API_KEY": "h-secret"])
        let values = lines + ["m-secret", "h-secret"]

        for (connection, tool) in [("srv", "die"), ("missing", "echo"), ("web", "search")] {
            let answer = await bench.call(tool, of: connection)
            #expect(answer.isError)
            let failure = try #require(bench.failure(of: connection))
            var texts = [answer.text, failure.short, failure.detail, failure.output]
            if connection != "srv" {
                let refusal = await #expect(throws: ConnectionCallRefusal.self) {
                    try await bench.gateway.listedTools(of: connection)
                }
                texts += [refusal?.description, refusal?.failure?.detail].compactMap(\.self)
            }
            #expect(texts.contains { $0.contains("••••") })
            for text in texts {
                #expect(!values.contains(where: text.contains), "\(connection): \(text)")
            }
        }
        #expect(bench.failure(of: "missing")?.cause == .notFound(program: "/no/such/••••/server"))
        await bench.gateway.stopAll()
    }

    // MARK: - SSH

    private static func sshTools(_ machine: any GatewayMachine) async throws {
        let bench = try await Bench(machine)
        try await bench.saveHost()
        #expect(try await bench.gateway.tools(of: "app", for: agent).map(\.name) == ["exec", "download", "upload"])
        let automation = ConnectionCaller.automation(tools: ["app.exec"])
        #expect(try await bench.gateway.tools(of: "app", for: automation).map(\.name) == ["exec"])

        let unknown = await bench.call("scp", of: "app")
        #expect(unknown == .error("app has no tool scp: its tools are exec, download and upload."))
        let withoutFolder = await bench.call("download", of: "app", ["local_path": "a", "remote_path": "a"])
        #expect(withoutFolder.isError)
        #expect(bench.stand.journal.records().isEmpty)
    }

    private static func sshFailures(_ machine: any GatewayMachine) async throws {
        let denied = Data("deploy@app.example: Permission denied (publickey).".utf8)
        let ssh = SSHAnswers([
            .success(ProcessResult(status: 255, stderr: denied)),
            .failure(.timedOut(executable: "ssh")),
            .failure(.executableNotFound("ssh")),
        ])
        let bench = try await Bench(machine, ssh: ssh)
        try await bench.saveHost()
        let command: [String: JSONValue] = ["command": "find / -name app.log"]

        _ = await bench.call("exec", of: "app", command)
        #expect(bench.failure(of: "app")?.cause == .keyNotAccepted)

        let slow = await bench.call("exec", of: "app", command)
        #expect(slow == .error("The command took longer than 600 seconds."))
        let reached = try #require(bench.stand.journal.records()["app"])
        #expect(reached.failure == nil && reached.failingSince == nil)

        #expect((await bench.call("exec", of: "app", command)).isError)
        #expect(bench.failure(of: "app")?.short == "Didn't start: ssh not found")
    }
}
