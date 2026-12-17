import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarProtocol

/// The bytes a host writes on one stream, in DATA chunks, each after the one before.
private struct StreamWriter {
    let connection: FrameConnection
    let stream: UInt32
    private var offset = 0

    init(_ connection: FrameConnection, stream: UInt32) {
        self.connection = connection
        self.stream = stream
    }

    /// Writes `bytes` as one chunk, flagged `end` when `end`.
    mutating func write(_ bytes: [UInt8], end: Bool = false) async throws {
        try await connection.write(
            DataChunk(stream: stream, offset: UInt64(offset), flags: end ? .end : [], bytes: bytes)
        )
        offset += bytes.count
    }

    /// Writes `text` as one chunk.
    mutating func write(_ text: String, end: Bool = false) async throws {
        try await write(Array(text.utf8), end: end)
    }
}

@Suite("What a stream keeps of a host's bytes", .hangGuard)
struct StreamLimitsTests {
    private static let rescan = [FileEvent(path: "/root", flags: .mustRescan)]

    private static func line(_ events: [FileEvent]) throws -> String {
        try #require(String(bytes: try RPCCoding.encoder.encode(events), encoding: .utf8)) + "\n"
    }

    // MARK: - An answer read whole

    @Test("An answer as large as its limit is read whole")
    func answerAtItsLimit() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        var writer = StreamWriter(host, stream: 1)
        try await writer.write("[1,2,")
        try await writer.write("3]", end: true)
        #expect(try await StreamedAnswer.read([Int].self, from: stream, byteLimit: 7) == [1, 2, 3])
    }

    @Test("An answer that runs past its limit is refused as too large without its end, and its stream let go")
    func runawayAnswer() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        try await write(3, on: 1, to: host, end: false)
        await #expect(throws: HostError.refused(.tooLarge)) {
            try await StreamedAnswer.read([UInt8].self, from: stream, byteLimit: 64 * 1024)
        }
        try await write(8, on: 1, to: host)
        #expect(await eventually { await host.window.inFlight == 0 })
    }

    // MARK: - Live lines

    @Test("Lines as long as the limit are read to the stream's end")
    func linesAtTheirLimit() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        var writer = StreamWriter(host, stream: 1)
        try await writer.write("1\n2")
        try await writer.write("2\n", end: true)
        let (lines, continuation) = AsyncStream.makeStream(of: Int.self)
        let end = await HostLiveLines.read(stream, as: Int.self, into: continuation, lineLimit: 2)
        continuation.finish()
        #expect(end == .ended)
        #expect(await lines.all == [1, 22])
    }

    @Test("A line that runs past its limit ends the read without its newline")
    func runawayLine() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        try await write(3, on: 1, to: host, end: false)
        let (lines, continuation) = AsyncStream.makeStream(of: Int.self)
        let end = await HostLiveLines.read(stream, as: Int.self, into: continuation, lineLimit: 64 * 1024)
        continuation.finish()
        #expect(end == .unreadable)
        #expect(await lines.all.isEmpty)
    }

    @Test("Every line is kept while the lines held stay within their limit; past it the read ends")
    func heldLines() async throws {
        let (host, client) = await connectionPair()
        let within = await client.inboundStream(1)
        var writer = StreamWriter(host, stream: 1)
        try await writer.write("1\n2\n3\n", end: true)
        let (kept, keeping) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingOldest(.max))
        #expect(await HostLiveLines.read(within, as: Int.self, into: keeping, heldLimit: 3) == .ended)
        keeping.finish()
        #expect(await kept.all == [1, 2, 3])

        let past = await client.inboundStream(3)
        var runaway = StreamWriter(host, stream: 3)
        try await runaway.write("1\n2\n3\n4\n")
        let (held, holding) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingOldest(.max))
        #expect(await HostLiveLines.read(past, as: Int.self, into: holding, heldLimit: 3) == .unreadable)
        holding.finish()
        #expect(await held.all == [1, 2, 3, 4])
    }

    @Test("The bytes held count only the lines the consumer has not taken")
    func heldBytesForgetWhatWasTaken() {
        var held = HostLiveLines.HeldBytes()
        held.add(10, holding: 1)
        held.add(20, holding: 2)
        #expect(held.bytes == 30)
        held.add(5, holding: 1)
        #expect(held.bytes == 5)
        held.add(7, holding: 0)
        #expect(held.bytes == 0)
    }

    // MARK: - Folder watch

    @Test("A watch's line past its limit comes as a rescan; the lines around it as they are")
    func runawayWatchLine() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        let batch = [FileEvent(path: "/root/a", flags: [])]
        let line = try Self.line(batch)
        var writer = StreamWriter(host, stream: 1)
        try await writer.write(line + String(repeating: "x", count: line.count))
        try await writer.write(String(repeating: "x", count: line.count) + "\n" + line, end: true)
        let (batches, continuation) = AsyncStream.makeStream(of: [FileEvent].self)
        let end = await HostFolderWatcher.read(stream, into: continuation, rescan: Self.rescan, lineLimit: line.count)
        continuation.finish()
        #expect(end == .ended(told: true))
        #expect(await batches.all == [batch, Self.rescan, batch])
    }

    @Test("A watch holds its newest batches; when it drops one, a rescan comes after the rest")
    func watchBufferEndsOnRescan() async {
        let told = (0..<4).map { [FileEvent(path: "/root/\($0)", flags: [])] }
        let (within, keeping) = AsyncStream.makeStream(of: [FileEvent].self, bufferingPolicy: .bufferingNewest(4))
        for batch in told {
            HostFolderWatcher.tell(batch, to: keeping, rescan: Self.rescan)
        }
        keeping.finish()
        #expect(await within.all == told)

        let (past, dropping) = AsyncStream.makeStream(of: [FileEvent].self, bufferingPolicy: .bufferingNewest(2))
        for batch in told {
            HostFolderWatcher.tell(batch, to: dropping, rescan: Self.rescan)
        }
        dropping.finish()
        #expect(await past.all == [told[3], Self.rescan])
    }
}

extension AsyncStream {
    /// Collects a finished stream.
    fileprivate var all: [Element] {
        get async {
            var elements: [Element] = []
            for await element in self { elements.append(element) }
            return elements
        }
    }
}
