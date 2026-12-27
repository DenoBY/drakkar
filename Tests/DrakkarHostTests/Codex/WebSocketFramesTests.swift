import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarHost

@Suite("Codex server's WebSocket", .hangGuard)
struct WebSocketFramesTests {
    private static func events(
        of bytes: [UInt8],
        chunk: Int,
        messageCap: Int = 1 << 20
    ) throws -> [WebSocketReader.Event] {
        var reader = WebSocketReader(messageCap: messageCap)
        var isUpgraded = false
        var events: [WebSocketReader.Event] = []
        for start in stride(from: 0, to: bytes.count, by: chunk) {
            reader.append(Array(bytes[start..<min(start + chunk, bytes.count)]))
            if !isUpgraded { isUpgraded = try reader.takeUpgrade() }
            while isUpgraded, let event = try reader.next() { events.append(event) }
        }
        return events
    }

    @Test("The stream reads the same however it is cut", arguments: [1, 2, 7, 100_000])
    func readsAnyChunks(chunk: Int) throws {
        let bytes =
            ServerFrames.accepted + ServerFrames.text("first") + ServerFrames.frame(0x9, [1, 2])
            + ServerFrames.text("п😀")
            + ServerFrames.frame(0xA, []) + ServerFrames.frame(0x2, Array("binary".utf8))
            + ServerFrames.frame(0x8, [0x03, 0xE8])
        #expect(
            try Self.events(of: bytes, chunk: chunk) == [
                .message("first"), .ping([1, 2]), .message("п😀"), .message("binary"), .close([0x03, 0xE8]),
            ]
        )
    }

    @Test("Each form of a length reads and writes", arguments: [0, 125, 126, 65535, 65536])
    func lengthForms(length: Int) throws {
        let text = String(repeating: "a", count: length)
        #expect(try Self.events(of: ServerFrames.accepted + ServerFrames.text(text), chunk: 4096) == [.message(text)])
        let sent = try ServerFrames.unmasked(WebSocketRequest.text(text))
        #expect(sent.opcode == 0x1)
        #expect(sent.payload == Array(text.utf8))
    }

    @Test("Fragments join into one message, with a ping and a cut character between them")
    func joinsFragments() throws {
        let smile = Array("😀".utf8)
        let bytes =
            ServerFrames.accepted + ServerFrames.frame(0x1, Array(smile[..<2]), isFinal: false)
            + ServerFrames.frame(0x9, [])
            + ServerFrames.frame(0x0, [], isFinal: false) + ServerFrames.frame(0x0, Array(smile[2...]))
            + ServerFrames.text("next")
        #expect(try Self.events(of: bytes, chunk: 1) == [.ping([]), .message("😀"), .message("next")])
    }

    @Test(
        "A refused upgrade throws the server's status line",
        arguments: ["HTTP/1.1 403 Forbidden", "HTTP/1.1 200 OK", "SSH-2.0-OpenSSH 101"]
    )
    func refusedUpgrade(status: String) {
        #expect(throws: CodexWireError.refusedUpgrade(status)) {
            try Self.events(of: Array("\(status)\r\n\r\n".utf8), chunk: 5)
        }
    }

    @Test("An endless head, a long message and long fragments are too large")
    func tooLarge() {
        let endless = [UInt8](repeating: 0x61, count: WebSocketReader.headCap)
        #expect(throws: CodexWireError.tooLarge) { try Self.events(of: endless, chunk: endless.count) }
        let announced: [UInt8] = [0x81, 127, 0xFF, 0, 0, 0, 0, 0, 0, 0]
        #expect(throws: CodexWireError.tooLarge) { try Self.events(of: ServerFrames.accepted + announced, chunk: 1) }
        let fragments = ServerFrames.frame(0x1, [0x61, 0x61], isFinal: false) + ServerFrames.frame(0x0, [0x61, 0x61])
        #expect(throws: CodexWireError.tooLarge) {
            try Self.events(of: ServerFrames.accepted + fragments, chunk: 1, messageCap: 3)
        }
    }

    @Test(
        "A frame that breaks the protocol is malformed",
        arguments: [
            [0x81, 0x80, 0, 0, 0, 0], [0xC1, 0], [0x83, 0], [0x80, 0], [0x09, 0], [0x01, 0, 0x81, 0], [0x81, 1, 0xFF],
        ] as [[UInt8]]
    )
    func malformed(frame: [UInt8]) {
        #expect {
            try Self.events(of: ServerFrames.accepted + frame, chunk: 1)
        } throws: { error in
            guard case .malformed = error as? CodexWireError else { return false }
            return true
        }
    }

    @Test("The wire answers a ping and a close, and ends")
    func wireAnswers() async throws {
        let link = ScriptedLink()
        link.serve(ServerFrames.accepted + ServerFrames.text("early"))
        let wire = try await CodexWebSocketWire.open(link)
        #expect(try await wire.next() == "early")
        link.serve(ServerFrames.frame(0x9, [7]) + ServerFrames.text("after") + ServerFrames.frame(0x8, [0x03, 0xE8]))
        #expect(try await wire.next() == "after")
        #expect(try await wire.next() == nil)
        #expect(try await wire.next() == nil)
        await #expect(throws: CodexWireError.closed) { try await wire.send("late") }

        let answers = try link.written.dropFirst().map(ServerFrames.unmasked)
        #expect(answers.map(\.opcode) == [0xA, 0x8])
        #expect(answers.map(\.payload) == [[7], [0x03, 0xE8]])
    }

    @Test("A waiting read keeps neither a send nor the close back")
    func sendsWhileReading() async throws {
        let link = ScriptedLink()
        link.serve(ServerFrames.accepted)
        let wire = try await CodexWebSocketWire.open(link)
        async let message = wire.next()
        try await wire.send("question")
        #expect(try ServerFrames.unmasked(#require(link.written.last)).payload == Array("question".utf8))
        link.serve(ServerFrames.text("answer"))
        #expect(try await message == "answer")

        async let end = wire.next()
        wire.close()
        #expect(try await end == nil)
    }

    @Test("A refused upgrade and a server that hangs up close the link")
    func openFails() async {
        let refusing = ScriptedLink()
        refusing.serve(Array("HTTP/1.1 400 Bad Request\r\n\r\n".utf8))
        await #expect(throws: CodexWireError.refusedUpgrade("HTTP/1.1 400 Bad Request")) {
            _ = try await CodexWebSocketWire.open(refusing)
        }
        #expect(refusing.isClosed)

        let silent = ScriptedLink()
        silent.close()
        await #expect(throws: CodexWireError.closed) { _ = try await CodexWebSocketWire.open(silent) }
    }
}

/// A link whose other end is the test.
private final class ScriptedLink: CodexByteLink {
    private struct State {
        var written: [[UInt8]] = []
        var isClosed = false
    }

    private let state = Mutex(State())
    private let served = AsyncStream<[UInt8]>.makeStream()

    var written: [[UInt8]] { state.withLock { $0.written } }
    var isClosed: Bool { state.withLock { $0.isClosed } }

    func serve(_ bytes: [UInt8]) {
        served.continuation.yield(bytes)
    }

    func write(_ bytes: [UInt8]) async throws {
        state.withLock { $0.written.append(bytes) }
    }

    func read() async throws -> [UInt8]? {
        for await bytes in served.stream { return bytes }
        return nil
    }

    func close() {
        state.withLock { $0.isClosed = true }
        served.continuation.finish()
    }
}
