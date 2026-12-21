import DrakkarModel
import Foundation
import Testing

struct LSPJSONRPCTests {
    private func frame(_ body: String) -> Data {
        RPCFrame.encode(Data(body.utf8))
    }

    @Test("A frame is a Content-Length header, a blank line and the body")
    func encodesFrame() {
        let encoded = String(bytes: frame("{\"a\":1}"), encoding: .utf8)
        #expect(encoded == "Content-Length: 7\r\n\r\n{\"a\":1}")
    }

    @Test("Content-Length counts bytes, not characters")
    func lengthInBytes() {
        let encoded = String(bytes: frame("\"ё\""), encoding: .utf8) ?? ""
        #expect(encoded.hasPrefix("Content-Length: 4\r\n"))
    }

    @Test("A frame split across reads is assembled")
    func splitFrame() throws {
        var decoder = RPCFrameDecoder()
        let bytes = frame(#"{"jsonrpc":"2.0","method":"initialized","params":{}}"#)
        decoder.append(bytes.prefix(10))
        #expect(try decoder.nextMessage() == nil)
        decoder.append(bytes.dropFirst(10).prefix(25))
        #expect(try decoder.nextMessage() == nil)
        decoder.append(bytes.dropFirst(35))
        #expect(try decoder.nextMessage() == .notification(method: "initialized", params: [:]))
    }

    @Test("Several frames in one read come out one by one")
    func severalFrames() throws {
        var decoder = RPCFrameDecoder()
        var bytes = frame(#"{"jsonrpc":"2.0","id":1,"result":null}"#)
        bytes.append(frame(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"nope"}}"#))
        decoder.append(bytes)
        #expect(try decoder.nextMessage() == .response(id: .number(1), result: .success(.null)))
        let error = RPCResponseError(code: -32601, message: "nope")
        #expect(try decoder.nextMessage() == .response(id: .number(2), result: .failure(error)))
        #expect(try decoder.nextMessage() == nil)
    }

    @Test("Header names are case-insensitive and extra headers are ignored")
    func headers() throws {
        var decoder = RPCFrameDecoder()
        let body = #"{"jsonrpc":"2.0","id":"x","method":"workspace/configuration","params":{"items":[]}}"#
        let header =
            "content-length: \(body.utf8.count)\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n"
        decoder.append(Data((header + body).utf8))
        #expect(
            try decoder.nextMessage()
                == .request(id: .string("x"), method: "workspace/configuration", params: ["items": []])
        )
    }

    @Test("A header without Content-Length is a broken stream")
    func missingLength() {
        var decoder = RPCFrameDecoder()
        decoder.append(Data("Content-Type: x\r\n\r\n{}".utf8))
        #expect(throws: RPCFrameError.missingContentLength) { try decoder.nextBody() }
    }

    @Test("A Content-Length past 64 MiB is a broken stream, not a body to wait for")
    func hugeLength() {
        var decoder = RPCFrameDecoder()
        decoder.append(Data("Content-Length: 99999999999\r\n\r\n{}".utf8))
        #expect(throws: RPCFrameError.badContentLength("99999999999")) { try decoder.nextBody() }
    }

    @Test("A broken frame says what is wrong with it in words, not its case")
    func frameErrorWords() {
        #expect(ErrorText.of(RPCFrameError.missingContentLength) == "a message without a Content-Length header")
        #expect(ErrorText.of(RPCFrameError.badContentLength("x")) == "a message with the Content-Length x")
        #expect(ErrorText.of(RPCFrameError.malformedBody("bad")) == "a message that does not read: bad")
    }

    @Test("A malformed body is reported and the next frame still decodes")
    func malformedBody() throws {
        var decoder = RPCFrameDecoder()
        decoder.append(frame("{not json"))
        decoder.append(frame(#"{"jsonrpc":"2.0","method":"x"}"#))
        let thrown = #expect(throws: RPCFrameError.self) { try decoder.nextMessage() }
        guard case .malformedBody("message is not JSON", .some) = thrown else {
            Issue.record("The decoder's error is not carried for the log")
            return
        }
        #expect(try decoder.nextMessage() == .notification(method: "x", params: nil))
    }

    @Test("Integer ids and positions are encoded without a fraction")
    func integerEncoding() throws {
        let message = RPCMessage.request(id: .number(7), method: "m", params: ["line": 3])
        let body = String(bytes: try JSONEncoder().encode(message.json), encoding: .utf8) ?? ""
        #expect(body.contains("\"id\":7"))
        #expect(body.contains("\"line\":3"))
        #expect(!body.contains("7.0"))
    }

    @Test("JSON values keep booleans, numbers and nesting")
    func jsonValueRoundTrip() throws {
        let source = #"{"a":[true,1.5,"s",null],"b":{"c":false}}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(source.utf8))
        #expect(value == ["a": [true, 1.5, "s", nil], "b": ["c": false]])
        #expect(value.value(atPath: "b.c") == false)
    }
}
