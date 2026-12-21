import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

private let testSession = "1b6e0006-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

/// Holds callers until it is opened.
private actor Gate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        open = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@Suite("Hook server flow checks", .hangGuard)
struct FlowCheckServerTests {
    private let body = Data(#"{"hook_event_name":"Stop","session_id":"\#(testSession)","stop_hook_active":false}"#.utf8)
    private let decision = Data(#"{"decision":"block","reason":"Tests fail."}"#.utf8)

    private func flowURL(of endpoint: HookEndpoint, line: String, check: String, limit: Duration) throws -> URL {
        let hookURL = endpoint.url.absoluteString
        return try #require(URL(string: FlowHooks.flowURL(hookURL: hookURL, line: line, check: check, limit: limit)))
    }

    private func post(
        _ url: URL,
        token: String?,
        body: Data? = nil,
        timeout: TimeInterval = 30
    ) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body ?? self.body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue("pane-1", forHTTPHeaderField: "X-Drakkar-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = timeout
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    @Test("A check slower than the request timeout still gets its decision back; no hook event comes out")
    func slowCheck() async throws {
        // Long enough for a loaded machine to send the request in full: a shorter one cut the connection
        // before the request was read (NSURLErrorDomain -1005). The line's minute keeps the check's own deadline
        // out of the way.
        let seen = Mutex<[HookRequest]>([])
        let serverPort = Mutex<Int?>(nil)
        let decision = decision
        let receiver = RecordingHookReceiver(
            flowChecks: { request in
                seen.withLock { $0.append(request) }
                // An idle connection opened now times out after the check's: once the server cuts it, the
                // check's request timeout is past, however late a loaded machine runs the timers.
                guard let port = serverPort.withLock({ $0 }), let idle = try? RawClient(port: port),
                    (try? await idle.open()) != nil
                else { return nil }
                _ = await idle.readToEnd()
                return decision
            }
        )
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            limits: HookLimits(requestTimeout: .seconds(5))
        )
        let endpoint = try await server.start()
        serverPort.withLock { $0 = endpoint.url.port }
        let url = try flowURL(of: endpoint, line: "tests", check: "c0ffee", limit: .seconds(60))
        let (status, reply) = try await post(url, token: "t0k")
        #expect(status == 200)
        #expect(reply == decision)
        let checked = seen.withLock { $0 }
        #expect(checked.map(\.flow) == [FlowCheckCall(line: "tests", check: "c0ffee", limit: .seconds(60))])
        #expect(checked.map(\.agentID) == ["pane-1"] && checked.map(\.agent) == [.claude])
        #expect(checked.map(\.body) == [[UInt8](body)])

        // A real hook after it is the first event: the check never reached the stream.
        _ = try await post(endpoint.url, token: "t0k")
        var events = receiver.events.makeAsyncIterator()
        #expect(await events.next()?.endsTurn == true)
        await server.stop()
    }

    @Test("A busy check pool refuses more checks with 503, while /hook still answers")
    func separatePool() async throws {
        let gate = Gate()
        let receiver = RecordingHookReceiver(
            flowChecks: { _ in
                await gate.wait()
                return nil
            }
        )
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            limits: HookLimits(generalConnections: 4, longRequests: 2)
        )
        let endpoint = try await server.start()
        let url = try flowURL(of: endpoint, line: "tests", check: "c0ffee", limit: .seconds(60))
        let first = Task { try await post(url, token: "t0k") }
        let second = Task { try await post(url, token: "t0k") }
        #expect(await eventually { server.openLongRequests == 2 })
        // Both moved out of the general pool once their heads were read.
        #expect(await eventually { server.openConnections == 0 })

        #expect(try await post(url, token: "t0k").0 == 503)
        for _ in 0..<6 {
            #expect(try await post(endpoint.url, token: "t0k").0 == 200)
        }

        await gate.release()
        #expect(try await first.value.0 == 200)
        #expect(try await second.value.0 == 200)
        #expect(await eventually { server.openLongRequests == 0 })
        await server.stop()
    }

    @Test("A copy takes a slot of the checks' pool for as long as it copies; a check finds it full")
    func copyTakesLongSlot() async throws {
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            limits: HookLimits(generalConnections: 4, longRequests: 1)
        )
        let endpoint = try await server.start()
        let gate = Gate()
        receiver.fill.withLock {
            $0 = { _ in
                await gate.wait()
                return true
            }
        }
        let copyURL = endpoint.url.deletingLastPathComponent().appending(path: "copy")
        let copy = Task { try await post(copyURL, token: "t0k", body: Data(#"{"copy":"/tmp/agent-a1"}"#.utf8)) }
        #expect(await eventually { server.openLongRequests == 1 })
        #expect(await eventually { server.openConnections == 0 })

        let check = try flowURL(of: endpoint, line: "tests", check: "c0ffee", limit: .seconds(1))
        #expect(try await post(check, token: "t0k").0 == 503)
        #expect(try await post(endpoint.url, token: "t0k").0 == 200)

        await gate.release()
        #expect(try await copy.value == (200, Data()))
        #expect(await eventually { server.openLongRequests == 0 })
        await server.stop()
    }

    @Test("A check past its line's limit plus the margin is answered empty and cancelled")
    func deadline() async throws {
        // The default request timeout, 10 s, does not cut the request before it is read, as 200 ms did
        // under load; once it is read, only the check's deadline, 1 s plus FlowCheckCall.margin, ends it. The check and
        // the caller wait longer than the hang guard: no other end comes first.
        let (ends, ended) = AsyncStream.makeStream(of: Bool.self)
        let receiver = RecordingHookReceiver(
            flowChecks: { _ in
                try? await Task.sleep(for: .seconds(3600))
                ended.yield(Task.isCancelled)
                return nil
            }
        )
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let started = ContinuousClock.now
        let url = try flowURL(of: endpoint, line: "tests", check: "c0ffee", limit: .seconds(1))
        let (status, reply) = try await post(url, token: "t0k", timeout: 3600)
        #expect(status == 200 && reply.isEmpty)
        // Not before the deadline; a loaded machine only makes the wait longer.
        #expect(ContinuousClock.now - started >= .seconds(1) + FlowCheckCall.margin)
        // The check ends as soon as it is cancelled; uncancelled, only after its hour.
        var end = ends.makeAsyncIterator()
        #expect(await end.next() == true)
        await server.stop()
    }

    @Test("A check without a line is 400, without the token 403; neither reaches the provider")
    func refused() async throws {
        let asked = Mutex(0)
        let receiver = RecordingHookReceiver(
            flowChecks: { _ in
                asked.withLock { $0 += 1 }
                return nil
            }
        )
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let base = endpoint.url.deletingLastPathComponent().appending(path: "flow")
        #expect(
            try await post(base.appending(queryItems: [URLQueryItem(name: "flow", value: "w")]), token: "t0k").0 == 400
        )
        let check = try flowURL(of: endpoint, line: "l", check: "c0ffee", limit: .seconds(1))
        #expect(try await post(check, token: "wrong").0 == 403)
        #expect(try await post(check, token: "t0k").0 == 200)
        #expect(asked.withLock { $0 } == 1)
        await server.stop()
    }
}
