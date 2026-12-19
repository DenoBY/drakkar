import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

private let testSession = "1b6e0005-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

@Suite("Hook server", .hangGuard)
struct HookServerTests {
    private let body = Data(
        #"{"hook_event_name":"PermissionRequest","session_id":"\#(testSession)","cwd":"/tmp/x","tool_name":"Bash","tool_input":{"command":"ls"}}"#
            .utf8
    )

    private func post(
        _ body: Data,
        to endpoint: HookEndpoint,
        token: String?,
        agent: String? = "pane-1",
        method: String = "POST",
        route: HookRoute = .hook
    ) async throws -> (Int, Data) {
        let url = endpoint.url.deletingLastPathComponent().appending(path: route.rawValue.dropFirst())
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = method == "POST" ? body : nil
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue(agent, forHTTPHeaderField: "X-Drakkar-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    @Test("A POSTed hook with the token comes out as an event with the pane id")
    func roundTrip() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        #expect(endpoint.url.host() == "127.0.0.1")
        #expect(endpoint.url.port.map { $0 > 0 } == true)
        #expect(endpoint.token == "t0k")

        let (status, reply) = try await post(body, to: endpoint, token: "t0k")
        #expect(status == 200)
        #expect(reply.isEmpty)

        var events = receiver.events.makeAsyncIterator()
        let event = try #require(await events.next())
        #expect(event.agent == .claude)
        #expect(event.sessionID == testSession)
        #expect(event.paneID == "pane-1")
        #expect(event.kind == .needsUser(activity: "Bash", ask: AgentAsk.Draft(verb: .run, subject: .command("ls"))))
        #expect(event.status == .needsYou)
        #expect(event.receivedAt != nil)
        await server.stop()
    }

    @Test("start() twice returns the same endpoint")
    func startTwice() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver)
        let first = try await server.start()
        #expect(try await server.start() == first)
        #expect(first.token.count == 64)
        await server.stop()
    }

    @Test("Requests without the right token, with broken JSON or not POST are refused")
    func refused() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        #expect(try await post(body, to: endpoint, token: "wrong").0 == 403)
        #expect(try await post(body, to: endpoint, token: nil).0 == 403)
        #expect(try await post(Data("{not json".utf8), to: endpoint, token: "t0k").0 == 400)
        #expect(try await post(body, to: endpoint, token: "t0k", method: "GET").0 == 405)

        let (status, _) = try await post(body, to: endpoint, token: "t0k", agent: "")
        #expect(status == 200)
        var events = receiver.events.makeAsyncIterator()
        let event = try #require(await events.next())
        // Only the last request got through; an empty header means no pane.
        #expect(event.paneID == nil)
        await server.stop()
    }

    @Test(
        "Hooks are answered with what the receiver gives, and status lines read in the dialect the server is given"
    )
    func injectedDialect() async throws {
        let receiver = RecordingHookReceiver { body, agentID in
            guard !body.isEmpty else { return nil }
            let session = String(bytes: body, encoding: .utf8) ?? ""
            let event = AgentEvent(
                agent: .claude,
                paneID: agentID,
                sessionID: session,
                kind: .sessionStarted(reason: .startup, title: nil)
            )
            return (event, .context)
        }
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            agents: AgentDefinitions([PlainAgent()])
        )
        receiver.contextAnswers.withLock { $0["pane-1"] = Data("context: ctx".utf8) }
        let endpoint = try await server.start()

        let (status, reply) = try await post(Data("s-9".utf8), to: endpoint, token: "t0k")
        #expect(status == 200)
        #expect(String(bytes: reply, encoding: .utf8) == "context: ctx")
        var events = receiver.events.makeAsyncIterator()
        let event = try #require(await events.next())
        #expect(event.sessionID == "s-9")
        #expect(event.paneID == "pane-1")

        let line = try await post(Data("opus".utf8), to: endpoint, token: "t0k", route: .statusLine)
        #expect(line.0 == 200)
        #expect(line.1.isEmpty)
        #expect(receiver.statusLines.withLock { $0 } == [Data("opus".utf8)])
        #expect(try await post(Data(), to: endpoint, token: "t0k").0 == 400)
        await server.stop()
    }

    @Test("/env gives the secrets of the pane X-Drakkar-Agent names; no pane, no token or a wrong one gets none")
    func environmentOfCaller() async throws {
        let server = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k", peers: EverySessionsPeers())
        let endpoint = try await server.start()
        let asked = Mutex<[String]>([])
        await server.provideAgentEnvironment(
            AgentEnvironmentProvider(
                paneSession: { ["pane-a": 4242, "pane-b": 4343][$0] },
                secrets: { agentID in
                    asked.withLock { $0.append(agentID) }
                    return ["pane-a": ["A_KEY": "a"], "pane-b": ["B_KEY": "b"]][agentID] ?? [:]
                }
            )
        )
        let none = Data()
        let own = try await post(none, to: endpoint, token: "t0k", agent: "pane-a", route: .env)
        #expect(own.0 == 200 && String(bytes: own.1, encoding: .utf8) == "export A_KEY=a\n")
        let unknown = try await post(none, to: endpoint, token: "t0k", agent: "pane-x", route: .env)
        #expect(unknown.0 == 200 && unknown.1.isEmpty)
        let elsewhere = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k")
        let elsewhereEndpoint = try await elsewhere.start()
        await elsewhere.provideAgentEnvironment(
            AgentEnvironmentProvider(paneSession: { _ in 4242 }, secrets: { _ in ["A_KEY": "a"] })
        )
        #expect(try await post(none, to: elsewhereEndpoint, token: "t0k", agent: "pane-a", route: .env).0 == 403)
        await elsewhere.stop()
        #expect(try await post(none, to: endpoint, token: "t0k", agent: nil, route: .env).0 == 400)
        #expect(try await post(none, to: endpoint, token: "t0k", agent: "", route: .env).0 == 400)
        #expect(try await post(none, to: endpoint, token: nil, agent: "pane-b", route: .env).0 == 403)
        #expect(try await post(none, to: endpoint, token: "wrong", agent: "pane-b", route: .env).0 == 403)
        #expect(asked.withLock { $0 } == ["pane-a"])
        await server.stop()
    }

    @Test("forget hands the session to the receiver")
    func forgetGoesToTheReceiver() async {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver)
        server.forget(session: testSession)
        #expect(await eventually { receiver.forgotten.withLock { $0 } == [testSession] })
    }

    @Test("Hooks reach the receiver in the order read: a large PostToolUse, then a PermissionRequest, needs you")
    func hooksInOrder() async throws {
        let receiver = SlowToolEnds()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let output = String(repeating: "x", count: 2 << 20)
        let toolEnd = Data(
            #"{"hook_event_name":"PostToolUse","session_id":"\#(testSession)","cwd":"/tmp/x","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"\#(output)"}}"#
                .utf8
        )
        let first = Task { try await post(toolEnd, to: endpoint, token: "t0k") }
        // Read whole and being read by the receiver: the permission comes after it.
        await receiver.entered.wait()
        let second = Task { try await post(body, to: endpoint, token: "t0k") }
        #expect(try await first.value.0 == 200)
        #expect(try await second.value.0 == 200)
        var events = receiver.recording.events.makeAsyncIterator()
        #expect(await events.next()?.status == .working)
        #expect(await events.next()?.status == .needsYou)
        await server.stop()
    }

    @Test("A session forgotten after a hook reaches the receiver after it")
    func forgetInOrder() async throws {
        let receiver = SlowToolEnds()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let toolEnd = Data(
            #"{"hook_event_name":"PostToolUse","session_id":"\#(testSession)","cwd":"/tmp/x","tool_name":"Bash","tool_input":{"command":"ls"}}"#
                .utf8
        )
        let hook = Task { try await post(toolEnd, to: endpoint, token: "t0k") }
        await receiver.entered.wait()
        server.forget(session: testSession)
        #expect(try await hook.value.0 == 200)
        #expect(await eventually { receiver.recording.forgotten.withLock { $0 } == [testSession] })
        #expect(receiver.forgottenAfterHook.withLock { $0 })
        await server.stop()
    }

    @Test("An MCP request with ${DRAKKAR_TOKEN} itself is refused and said once through unexpandedMCPHeaders")
    func unexpandedMCPToken() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let ping = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        #expect(try await post(ping, to: endpoint, token: "${DRAKKAR_TOKEN}", route: .mcp).0 == 403)
        var signals = server.unexpandedMCPHeaders.makeAsyncIterator()
        // Without X-Drakkar-Agent-Kind the request is the default agent's.
        #expect(await signals.next() == .claude)
        await server.stop()
        #expect(await signals.next() == nil)
    }

    @Test("A wrong MCP token and ${DRAKKAR_TOKEN} on a hook route are refused without a signal")
    func unexpandedTokenElsewhere() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let ping = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        #expect(try await post(ping, to: endpoint, token: "wrong", route: .mcp).0 == 403)
        #expect(try await post(ping, to: endpoint, token: nil, route: .mcp).0 == 403)
        #expect(try await post(body, to: endpoint, token: "${DRAKKAR_TOKEN}").0 == 403)
        #expect(try await post(body, to: endpoint, token: "${DRAKKAR_TOKEN}", route: .statusLine).0 == 403)
        await server.stop()
        var signals = server.unexpandedMCPHeaders.makeAsyncIterator()
        #expect(await signals.next() == nil)
    }

    @Test("A wrong token is refused right after the headers, without waiting for the body")
    func refusedBeforeBody() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let client = try RawClient(port: try #require(endpoint.url.port))
        try await client.open()
        // The body is announced and never sent: only a refusal at the head can answer this.
        try await client.send("POST /hook HTTP/1.1\r\nX-Drakkar-Token: nope\r\nContent-Length: 1000000\r\n\r\n{")
        #expect(await client.readToEnd().hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        await server.stop()
    }

    @Test("Garbage in a chunked body closes the connection with 400")
    func garbageChunked() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let port = try #require(endpoint.url.port)
        let head = "POST /hook HTTP/1.1\r\nX-Drakkar-Token: t0k\r\nTransfer-Encoding: chunked\r\n\r\n"

        let bad = try RawClient(port: port)
        try await bad.open()
        try await bad.send(head + "zz\r\n")
        #expect(await bad.readToEnd().hasPrefix("HTTP/1.1 400 "))

        let endless = try RawClient(port: port)
        try await endless.open()
        try await endless.send(head + String(repeating: "1", count: HTTPRequestReader.maxLineBytes + 1))
        #expect(await endless.readToEnd().hasPrefix("HTTP/1.1 400 "))
        await server.stop()
    }

    @Test("Connections over the limit are closed at once; slots free up when connections end")
    func connectionCap() async throws {
        // Idle clients must outlive a slow run: the request timeout would close them first.
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            limits: HookLimits(generalConnections: 2, requestTimeout: .seconds(600))
        )
        let endpoint = try await server.start()
        let port = try #require(endpoint.url.port)
        let idle = try [RawClient(port: port), RawClient(port: port)]
        for client in idle {
            try await client.open()
            try await client.send("POST /hook HTTP/1.1\r\n")
        }
        #expect(await eventually { server.openConnections == 2 })

        let extra = try RawClient(port: port)
        try await extra.open()
        #expect(await extra.readToEnd().isEmpty)
        #expect(server.openConnections == 2)

        idle.forEach { $0.close() }
        #expect(await eventually { server.openConnections == 0 })
        let (status, _) = try await post(body, to: endpoint, token: "t0k")
        #expect(status == 200)
        await server.stop()
    }

    @Test(
        "A copy reaches the host with its path and reuse; the empty reply waits for it, and no event comes out"
    )
    func agentCopy() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let seen = Mutex<[AgentCopyPost]>([])
        let finished = Mutex(false)
        receiver.fill.withLock {
            $0 = { post in
                seen.withLock { $0.append(post) }
                try? await Task.sleep(for: .milliseconds(200))
                finished.withLock { $0 = true }
                return true
            }
        }
        let body = Data(#"{"copy":"/agents/ws 1/agent-a1","reused":true}"#.utf8)
        let (status, reply) = try await post(body, to: endpoint, token: "t0k", route: .copy)
        #expect(status == 200)
        #expect(reply.isEmpty)
        #expect(finished.withLock { $0 })
        let copy = URL(filePath: "/agents/ws 1/agent-a1", directoryHint: .isDirectory)
        let expected = AgentCopyPost(copy: copy, reused: true)
        #expect(seen.withLock { $0 } == [expected])

        // A real hook after it is the first event: the copy never reached the stream.
        _ = try await post(self.body, to: endpoint, token: "t0k")
        var events = receiver.events.makeAsyncIterator()
        #expect(await events.next()?.status == .needsYou)
        await server.stop()
    }

    @Test("A copy Drakkar did nothing for is 404: the hook links itself")
    func agentCopyNotDone() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let body = Data(#"{"copy":"/tmp/agent-a1"}"#.utf8)
        let seen = Mutex<[AgentCopyPost]>([])
        receiver.fill.withLock {
            $0 = { post in
                seen.withLock { $0.append(post) }
                return false
            }
        }
        #expect(try await post(body, to: endpoint, token: "t0k", route: .copy).0 == 404)
        #expect(seen.withLock { $0.map(\.reused) } == [false])
        await server.stop()
    }

    @Test("A copy still going at the deadline is stopped and answered 202: Drakkar was on it, the hook leaves it")
    func agentCopyPastDeadline() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            timing: HookServerTiming(copyDeadline: .milliseconds(300))
        )
        let endpoint = try await server.start()
        let stopped = Mutex(false)
        // The copy outlasts the hang guard: only the server's own deadline answers the request.
        receiver.fill.withLock {
            $0 = { _ in
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch {
                    stopped.withLock { $0 = true }
                }
                return true
            }
        }
        let body = Data(#"{"copy":"/tmp/agent-a1"}"#.utf8)
        #expect(try await post(body, to: endpoint, token: "t0k", route: .copy).0 == 202)
        #expect(await eventually { stopped.withLock { $0 } })
        await server.stop()
    }

    @Test("A copy without the right token is 403, with no absolute path in its body 400; neither is copied")
    func agentCopyRefused() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let asked = Mutex(0)
        receiver.fill.withLock {
            $0 = { _ in
                asked.withLock { $0 += 1 }
                return true
            }
        }
        let good = Data(#"{"copy":"/tmp/agent-a1"}"#.utf8)
        #expect(try await post(good, to: endpoint, token: "wrong", route: .copy).0 == 403)
        #expect(try await post(good, to: endpoint, token: nil, route: .copy).0 == 403)
        for bad in [#"{"copy":"tmp/agent-a1"}"#, #"{"copy":""}"#, #"{"copy":5}"#, "{}", "{not json"] {
            #expect(try await post(Data(bad.utf8), to: endpoint, token: "t0k", route: .copy).0 == 400, "\(bad)")
        }
        #expect(asked.withLock { $0 } == 0)
        #expect(try await post(good, to: endpoint, token: "t0k", agent: nil, route: .copy).0 == 200)
        #expect(asked.withLock { $0 } == 1)
        await server.stop()
    }

    @Test("The SessionStart command posts to the server with real curl")
    func sessionStartWithCurl() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let result = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
            ProcessRequest(
                executable: "/bin/sh",
                arguments: ["-c", HookSettings.sessionStartCommand],
                environment: [
                    "DRAKKAR_HOOK_URL": endpoint.url.absoluteString,
                    "DRAKKAR_TOKEN": "t0k",
                    "DRAKKAR_AGENT_ID": "pane-2",
                    "NO_PROXY": "127.0.0.1,localhost",
                    "no_proxy": "127.0.0.1,localhost",
                ],
                input: Data(
                    #"{"hook_event_name":"SessionStart","session_id":"\#(testSession)","source":"resume"}"#.utf8
                )
            )
        )
        #expect(result.succeeded)
        #expect(result.stdout.isEmpty)
        let event = try #require(await nextEvent(of: receiver))
        #expect(event.kind == .sessionStarted(reason: .resume, title: nil))
        #expect(event.paneID == "pane-2")
        await server.stop()
    }

    @Test(
        "SessionStart of a pane the host gives context gets it as JSON output; other events and panes get empty replies"
    )
    func sessionContext() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        receiver.contextAnswers.withLock {
            $0["group"] = ClaudeContextOutput.json("This workspace holds api and web.", at: .sessionStart)
        }
        let start = Data(#"{"hook_event_name":"SessionStart","session_id":"\#(testSession)","source":"startup"}"#.utf8)

        let (status, reply) = try await post(start, to: endpoint, token: "t0k", agent: "group")
        #expect(status == 200)
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let output = try #require(json["hookSpecificOutput"] as? [String: String])
        #expect(output == ["hookEventName": "SessionStart", "additionalContext": "This workspace holds api and web."])
        #expect(await nextEvent(of: receiver)?.startsSession == true)

        #expect(try await post(start, to: endpoint, token: "t0k", agent: "plain").1.isEmpty)
        #expect(try await post(body, to: endpoint, token: "t0k", agent: "group").1.isEmpty)
        await server.stop()
    }

    @Test("PreToolUse of an edit gets the host's refusal as JSON; no refusal and other tools get empty replies")
    func editGuard() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let refusal = #"{"hookSpecificOutput":{"permissionDecision":"deny"}}"#
        receiver.editAnswers.withLock { $0["in-workspace"] = Data(refusal.utf8) }
        func edit(_ path: String, tool: String = "Edit") -> Data {
            Data(
                #"{"hook_event_name":"PreToolUse","session_id":"\#(testSession)","cwd":"/worktrees/drakkar/ws-3","tool_name":"\#(tool)","tool_input":{"file_path":"\#(path)"}}"#
                    .utf8
            )
        }
        let outside = edit("/projects/drakkar/Package.swift")

        let (status, reply) = try await post(outside, to: endpoint, token: "t0k", agent: "in-workspace")
        #expect(String(bytes: reply, encoding: .utf8) == refusal)
        #expect(status == 200)
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let output = try #require(json["hookSpecificOutput"] as? [String: String])
        #expect(output["permissionDecision"] == "deny")
        #expect(await nextEvent(of: receiver)?.kind == .working(activity: "Edit"))

        #expect(try await post(outside, to: endpoint, token: "t0k", agent: "main-agent").1.isEmpty)
        let bash = edit("/projects/drakkar/Package.swift", tool: "Bash")
        #expect(try await post(bash, to: endpoint, token: "t0k", agent: "in-workspace").1.isEmpty)
        await server.stop()
    }

    @Test("SessionStart of any source and SubagentStart get the context the host gives under their own event name")
    func contextForEverySource() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        receiver.contextAnswers.withLock { $0["group"] = ClaudeContextOutput.json("session ctx", at: .sessionStart) }
        for source in ["startup", "resume", "clear", "compact"] {
            let body = Data(
                #"{"hook_event_name":"SessionStart","session_id":"\#(testSession)","source":"\#(source)"}"#.utf8
            )
            let reply = try await post(body, to: endpoint, token: "t0k", agent: "group").1
            let text = String(bytes: reply, encoding: .utf8) ?? ""
            #expect(text.contains(#""hookEventName":"SessionStart""#))
            #expect(text.contains(#""additionalContext":"session ctx""#))
        }
        let sub = Data(
            #"{"hook_event_name":"SubagentStart","session_id":"\#(testSession)","agent_id":"a-1","agent_type":"Explore"}"#
                .utf8
        )
        receiver.contextAnswers.withLock { $0["group"] = ClaudeContextOutput.json("ctx", at: .subagentStart) }
        let reply = try await post(sub, to: endpoint, token: "t0k", agent: "group").1
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let output = try #require(json["hookSpecificOutput"] as? [String: String])
        #expect(output == ["hookEventName": "SubagentStart", "additionalContext": "ctx"])
        #expect(try await post(sub, to: endpoint, token: "t0k", agent: "plain").1.isEmpty)
        await server.stop()
    }

    /// The next event, `nil` when none arrives.
    private func nextEvent(of receiver: RecordingHookReceiver) async -> AgentEvent? {
        await eventually(first: receiver.events) { $0 }
    }
}

/// Claude Code with a status line whose body is the model.
private struct PlainAgent: AgentDefinition {
    private let base = ClaudeAgent()

    var kind: AgentKind { base.kind }
    var profile: AgentProfile { base.profile }
    var displayName: String { base.displayName }
    var productName: String { base.productName }
    var mark: String { base.mark }
    var installGuide: URL? { base.installGuide }
    var signInCommand: String { base.signInCommand }
    var instructionFiles: String { base.instructionFiles }
    var sessionVariables: SessionVariables { base.sessionVariables }
    var flowDialect: (any FlowDialect)? { base.flowDialect }
    var timings: AgentTimings { base.timings }

    func usage(statusLine body: Data) throws -> AgentUsage {
        AgentUsage(model: String(bytes: body, encoding: .utf8))
    }

    func ownsVariable(_ name: String) -> Bool { base.ownsVariable(name) }

    func command(for request: AgentCommandRequest) -> AgentCommand { base.command(for: request) }
}

@Suite("HTTP request reader")
struct HTTPRequestReaderTests {
    private let standard = HookLimits.standard

    private func read(_ parts: [String]) -> HTTPRequestReader.State {
        var reader = HTTPRequestReader()
        var state = HTTPRequestReader.State.incomplete
        for part in parts {
            state = reader.append(Data(part.utf8))
        }
        return state
    }

    @Test("A request split anywhere is complete only after the whole body")
    func contentLength() {
        let head = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Drakkar-Token: t\r\nContent-Length: 7\r\n\r\n"
        #expect(read([head]) == .incomplete)
        #expect(read([head, "{\"a\""]) == .incomplete)
        guard
            case .complete(let request) = read([
                "POST /hook HT", "TP/1.1\r\nHost: x\r\nX-Drakkar-Token: t\r\nContent-Length: 7\r\n\r\n{\"a\"", ":1}",
            ])
        else {
            Issue.record("request not complete")
            return
        }
        #expect(request.method == "POST")
        #expect(request.head.path == "/hook")
        #expect(request.header("x-drakkar-token") == "t")
        #expect(request.header("X-DRAKKAR-TOKEN") == "t")
        #expect(request.body == Data(#"{"a":1}"#.utf8))
    }

    @Test("A chunked body is joined")
    func chunked() {
        let state = read([
            "POST /hook HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n",
            "3\r\n{\"a\r\n",
            "4;ext=1\r\n\":1}\r\n0\r\n\r\n",
        ])
        guard case .complete(let request) = state else {
            Issue.record("request not complete")
            return
        }
        #expect(request.body == Data(#"{"a":1}"#.utf8))
        #expect(read(["POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n"]) == .incomplete)
    }

    @Test("Broken and oversized requests fail with a status")
    func failures() {
        #expect(read(["NONSENSE\r\n\r\n"]) == .failed(.badRequest))
        #expect(read(["POST / HTTP/1.1\r\nno colon\r\n\r\n"]) == .failed(.badRequest))
        #expect(read(["POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n"]) == .failed(.badRequest))
        #expect(read(["POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n"]) == .failed(.payloadTooLarge))
        let overBody = "POST / HTTP/1.1\r\nContent-Length: \(standard.bodyBytes + 1)\r\n\r\n"
        #expect(read([overBody]) == .failed(.payloadTooLarge))
        #expect(
            read(["POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n1\r\nA\r\n7fffffffffffffff\r\n"])
                == .failed(.payloadTooLarge)
        )
    }

    @Test("A head over its bytes or header fields is 431")
    func headTooLarge() {
        #expect(read([String(repeating: "x", count: standard.headBytes + 1)]) == .failed(.headersTooLarge))
        let long = "POST / HTTP/1.1\r\nX-Long: " + String(repeating: "x", count: standard.headBytes) + "\r\n\r\n"
        #expect(read([long]) == .failed(.headersTooLarge))
        let fields = (0..<standard.headerFields).map { "X-\($0): 1\r\n" }.joined()
        #expect(read(["POST / HTTP/1.1\r\n" + fields + "\r\n"]) != .failed(.headersTooLarge))
        #expect(read(["POST / HTTP/1.1\r\n" + fields + "X-More: 1\r\n\r\n"]) == .failed(.headersTooLarge))
    }

    @Test("The head is checked before any of the body is accepted")
    func checkBeforeBody() {
        var reader = HTTPRequestReader()
        let check: (HTTPHead) -> HookStatus? = { $0.header("x-drakkar-token") == "t" ? nil : .forbidden }
        #expect(
            reader.append(
                Data("POST / HTTP/1.1\r\nX-Drakkar-Token: no\r\nContent-Length: 9000\r\n\r\n".utf8),
                check: check
            ) == .failed(.forbidden)
        )
        #expect(reader.append(Data("more".utf8), check: check) == .failed(.forbidden))
    }

    @Test("Trailers are skipped; an endless line or too many bytes fail")
    func limits() {
        let chunked = "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"
        guard case .complete(let request) = read([chunked + "2\r\nok\r\n0\r\nX-Trailer: 1\r\n", "\r\n"]) else {
            Issue.record("request not complete")
            return
        }
        #expect(request.body == Data("ok".utf8))
        let longLine = String(repeating: "a", count: HTTPRequestReader.maxLineBytes + 1)
        #expect(read([chunked + longLine]) == .failed(.badRequest))
        #expect(read([chunked + "0\r\n" + longLine]) == .failed(.badRequest))

        var reader = HTTPRequestReader()
        let limit = standard.headBytes + standard.bodyBytes + HTTPRequestReader.framingBytes
        #expect(reader.append(Data((chunked + "8\r\n").utf8)) == .incomplete)
        #expect(reader.append(Data(count: limit)) == .failed(.payloadTooLarge))

        var chunks = HTTPRequestReader()
        var state = chunks.append(Data(chunked.utf8))
        let chunk = Data("100000\r\n".utf8) + Data(repeating: UInt8(ascii: "a"), count: 1 << 20) + Data("\r\n".utf8)
        while state == .incomplete {
            state = chunks.append(chunk)
        }
        #expect(state == .failed(.payloadTooLarge))
    }

    @Test("Bytes fed one at a time give the same request")
    func byteByByte() {
        let text = "POST /hook HTTP/1.1\r\nContent-Length: 2\r\n\r\nok"
        #expect(read(text.map { String($0) }) == read([text]))
    }

    @Test("A request without a body is complete after the headers")
    func noBody() {
        guard case .complete(let request) = read(["GET /hook HTTP/1.1\r\nHost: x\r\n\r\n"]) else {
            Issue.record("request not complete")
            return
        }
        #expect(request.method == "GET")
        #expect(request.body.isEmpty)
    }
}

/// Reads hooks as ``RecordingHookReceiver`` does, but holds each `PostToolUse` a while after saying it entered: a
/// hook read after it would overtake it if nothing kept the order.
private final class SlowToolEnds: QueuedHookReceiver, Sendable {
    let order = HookOrder()
    let recording = RecordingHookReceiver()
    let entered = Signal()
    /// True when a session was forgotten after a held hook was read.
    let forgottenAfterHook = Mutex(false)
    private let heldDone = Mutex(false)

    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> AgentHookReading? {
        if String(bytes: body.prefix(64), encoding: .utf8)?.contains("PostToolUse") == true {
            await entered.fire()
            try? await Task.sleep(for: .milliseconds(300))
            defer { heldDone.withLock { $0 = true } }
            return await recording.receiveHook(body, of: agent, agentID: agentID)
        }
        return await recording.receiveHook(body, of: agent, agentID: agentID)
    }

    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async {
        await recording.receiveStatusLine(body, of: agent, agentID: agentID)
    }

    func forget(session: String) async {
        forgottenAfterHook.withLock { $0 = heldDone.withLock { $0 } }
        await recording.forget(session: session)
    }

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool { false }
}

/// Fires once; a waiter before or after the fire goes on.
private actor Signal {
    private var fired = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if fired { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func fire() {
        fired = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
