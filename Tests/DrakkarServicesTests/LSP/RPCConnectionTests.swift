import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// An in-memory peer: tests feed server bytes in and read what the client wrote.
private final class FakeTransport: RPCTransport {
    let incoming: AsyncStream<Data>
    let server: AsyncStream<Data>.Continuation
    let written: AsyncStream<RPCMessage>
    private let writtenSink: AsyncStream<RPCMessage>.Continuation

    init() {
        (incoming, server) = AsyncStream.makeStream(of: Data.self)
        (written, writtenSink) = AsyncStream.makeStream(of: RPCMessage.self)
    }

    func enqueue(_ data: Data) {
        var decoder = RPCFrameDecoder()
        decoder.append(data)
        while case .some(.some(let message)) = try? decoder.nextMessage() {
            writtenSink.yield(message)
        }
    }

    func reply(_ message: RPCMessage) throws {
        server.yield(try message.frame())
    }
}

@Suite(.hangGuard)
struct RPCConnectionTests {
    private func connection(
        _ transport: FakeTransport,
        handler: @escaping RPCConnection.RequestHandler = { _, _ in nil }
    ) async -> RPCConnection {
        let connection = RPCConnection(transport: transport, handleRequest: handler)
        await connection.start()
        return connection
    }

    @Test("A request gets the result of the response with its id")
    func roundTrip() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport)
        var written = transport.written.makeAsyncIterator()
        let result = Task {
            try await connection.request("textDocument/definition", params: ["x": 1], timeout: .seconds(5))
        }
        let sent = try #require(await written.next())
        guard case .request(let id, let method, let params) = sent else {
            Issue.record("expected a request, got \(sent)")
            return
        }
        #expect(method == "textDocument/definition")
        #expect(params == ["x": 1])
        try transport.reply(.response(id: id, result: .success(["ok": true])))
        #expect(try await result.value == ["ok": true])
    }

    @Test("An error response throws with the server's code")
    func errorResponse() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport)
        var written = transport.written.makeAsyncIterator()
        let result = Task { try await connection.request("workspace/symbol", params: nil, timeout: nil) }
        let sent = try #require(await written.next())
        guard case .request(let id, _, _) = sent else {
            Issue.record("expected a request, got \(sent)")
            return
        }
        let error = RPCResponseError(code: RPCResponseError.serverNotInitialized, message: "not yet")
        try transport.reply(.response(id: id, result: .failure(error)))
        await #expect(throws: LSPError.response(method: "workspace/symbol", error: error)) { try await result.value }
    }

    @Test("Cancelling the caller sends $/cancelRequest and throws CancellationError")
    func cancellation() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport)
        var written = transport.written.makeAsyncIterator()
        let task = Task { try await connection.request("textDocument/completion", params: nil, timeout: nil) }
        let sent = try #require(await written.next())
        guard case .request(let id, _, _) = sent else {
            Issue.record("expected a request, got \(sent)")
            return
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await written.next() == .notification(method: "$/cancelRequest", params: ["id": id.json]))
    }

    @Test("A request without an answer times out and is cancelled on the server")
    func timeout() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport)
        var written = transport.written.makeAsyncIterator()
        await #expect(throws: LSPError.timedOut(method: "slow")) {
            try await connection.request("slow", params: nil, timeout: .milliseconds(50))
        }
        _ = await written.next()
        let sent = try #require(await written.next())
        guard case .notification(let method, _) = sent else {
            Issue.record("expected a notification, got \(sent)")
            return
        }
        #expect(method == "$/cancelRequest")
    }

    @Test("Server requests are acknowledged, answered by the handler, or refused")
    func serverRequests() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport) { method, params in
            method == "workspace/configuration"
                ? .array([params?["items"]?.arrayValue?.first?["section"] ?? .null]) : nil
        }
        var written = transport.written.makeAsyncIterator()
        try transport.reply(.request(id: .number(1), method: "window/workDoneProgress/create", params: ["token": "t"]))
        #expect(await written.next() == .response(id: .number(1), result: .success(.null)))
        try transport.reply(
            .request(id: .string("c"), method: "workspace/configuration", params: ["items": [["section": "a.b"]]])
        )
        #expect(await written.next() == .response(id: .string("c"), result: .success(["a.b"])))
        try transport.reply(.request(id: .number(2), method: "window/showDocument", params: nil))
        guard case .response(_, .failure(let error)) = try #require(await written.next()) else {
            Issue.record("expected an error response")
            return
        }
        #expect(error.code == RPCResponseError.methodNotFound)
        // The connection reads only while someone holds it.
        #expect(await !connection.isClosed)
    }

    @Test("Notifications reach the notification stream")
    func notifications() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport)
        var notifications = connection.notifications.makeAsyncIterator()
        try transport.reply(.notification(method: "$/progress", params: ["token": 1, "value": ["kind": "begin"]]))
        let notification = try #require(await notifications.next())
        #expect(notification.method == "$/progress")
        #expect(notification.params?["value"]?["kind"] == "begin")
    }

    @Test("The server closing its output fails waiting requests")
    func serverExit() async throws {
        let transport = FakeTransport()
        let connection = await connection(transport)
        var written = transport.written.makeAsyncIterator()
        let result = Task { try await connection.request("initialize", params: nil, timeout: nil) }
        _ = await written.next()
        transport.server.finish()
        await #expect(throws: LSPError.self) { try await result.value }
        #expect(throws: LSPError.self) { try connection.notify("exit", params: nil) }
    }
}
