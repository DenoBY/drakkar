import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Hook server")
struct HookServerTests {
    private let body = Data(
        #"{"hook_event_name":"PermissionRequest","session_id":"s-1","cwd":"/tmp/x","tool_name":"Bash","tool_input":{"command":"ls"}}"#
            .utf8
    )

    private func post(
        _ body: Data,
        to endpoint: HookEndpoint,
        token: String?,
        agent: String? = "pane-1",
        method: String = "POST"
    ) async throws -> (Int, Data) {
        var request = URLRequest(url: endpoint.url)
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
        let server = LocalHookServer(token: "t0k")
        let endpoint = try await server.start()
        #expect(endpoint.url.host() == "127.0.0.1")
        #expect(endpoint.url.port.map { $0 > 0 } == true)
        #expect(endpoint.token == "t0k")

        let (status, reply) = try await post(body, to: endpoint, token: "t0k")
        #expect(status == 200)
        #expect(reply.isEmpty)

        var events = server.events.makeAsyncIterator()
        let event = try #require(await events.next())
        #expect(event.name == .permissionRequest)
        #expect(event.sessionID == "s-1")
        #expect(event.agentID == "pane-1")
        #expect(event.toolName == "Bash")
        #expect(event.agentStatus == .needsYou)
        await server.stop()
    }

    @Test("start() twice returns the same endpoint")
    func startTwice() async throws {
        let server = LocalHookServer()
        let first = try await server.start()
        #expect(try await server.start() == first)
        #expect(first.token.count == 64)
        await server.stop()
    }

    @Test("Requests without the right token, with broken JSON or not POST are refused")
    func refused() async throws {
        let server = LocalHookServer(token: "t0k")
        let endpoint = try await server.start()
        #expect(try await post(body, to: endpoint, token: "wrong").0 == 403)
        #expect(try await post(body, to: endpoint, token: nil).0 == 403)
        #expect(try await post(Data("{not json".utf8), to: endpoint, token: "t0k").0 == 400)
        #expect(try await post(body, to: endpoint, token: "t0k", method: "GET").0 == 405)

        let (status, _) = try await post(body, to: endpoint, token: "t0k", agent: "")
        #expect(status == 200)
        var events = server.events.makeAsyncIterator()
        let event = try #require(await events.next())
        // Only the last request got through; an empty header means no pane.
        #expect(event.agentID == nil)
        await server.stop()
    }

    @Test("stop() ends the event stream")
    func stopEndsEvents() async throws {
        let server = LocalHookServer()
        _ = try await server.start()
        await server.stop()
        var events = server.events.makeAsyncIterator()
        #expect(await events.next() == nil)
    }

    @Test("Tokens compare equal only when every byte matches")
    func tokenComparison() {
        #expect(RequestHandler.constantTimeEqual("abc", "abc"))
        #expect(!RequestHandler.constantTimeEqual("abc", "abd"))
        #expect(!RequestHandler.constantTimeEqual("abc", "abcd"))
    }
}

@Suite("HTTP request reader")
struct HTTPRequestReaderTests {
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
        #expect(request.path == "/hook")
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
        #expect(
            read([String(repeating: "x", count: HTTPRequestReader.maxHeaderBytes + 1)]) == .failed(.payloadTooLarge)
        )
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
