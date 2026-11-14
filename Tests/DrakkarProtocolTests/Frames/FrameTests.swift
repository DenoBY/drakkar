import DrakkarProtocol
import Testing

struct FrameTests {
    static let samples: [Frame] = [
        .rpc(Array(#"{"jsonrpc":"2.0","method":"event","params":{}}"#.utf8)),
        .data(DataChunk(stream: 7, epoch: 3, offset: 1 << 40, flags: [.snapshot, .end], bytes: Array("a\r\nb".utf8))),
        .data(DataChunk(stream: 1, offset: 0, flags: .input, bytes: [0x03])),
        .data(DataChunk(stream: 2, offset: 5, bytes: [])),
        .credit(Credit(consumed: .max)),
        .credit(Credit(stream: 9, consumed: 12)),
        .ping(Ping(nonce: 1, sentAtMonotonicNanos: 123_456_789)),
        .pong(Ping(nonce: .max, sentAtMonotonicNanos: 0)),
    ]

    @Test(arguments: samples)
    func roundTrip(frame: Frame) throws {
        var decoder = FrameDecoder()
        decoder.append(frame.encoded)
        #expect(try decoder.next() == frame)
        #expect(try decoder.next() == nil)
        #expect(decoder.pendingByteCount == 0)
    }

    @Test func headerIsBigEndianLengthThenKind() {
        let bytes = Frame.credit(Credit(stream: 1, consumed: 2)).encoded
        #expect(bytes == [0, 0, 0, 13, 0x03, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2])
    }

    @Test func framesSurviveAnySplitOfTheStream() throws {
        let stream = Self.samples.flatMap(\.encoded)
        for step in [1, 2, 3, 5, 17, 64] {
            var decoder = FrameDecoder()
            var frames: [Frame] = []
            var index = 0
            while index < stream.count {
                decoder.append(stream[index..<min(index + step, stream.count)])
                index += step
                while let frame = try decoder.next() {
                    frames.append(frame)
                }
            }
            #expect(frames == Self.samples, "split by \(step)")
        }
    }

    @Test func largestFramesPass() throws {
        let rpc = Frame.rpc(Array(repeating: 0x20, count: Frame.maximumRPCBytes))
        let data = Frame.data(
            DataChunk(stream: 1, offset: 0, bytes: Array(repeating: 1, count: DataChunk.maximumBytes))
        )
        for frame in [rpc, data] {
            try frame.validate()
            var decoder = FrameDecoder()
            decoder.append(frame.encoded)
            #expect(try decoder.next() == frame)
        }
    }

    @Test func oversizedPayloadsAreRefusedOnBothSides() {
        let rpc = Frame.rpc(Array(repeating: 0x20, count: Frame.maximumRPCBytes + 1))
        let data = Frame.data(
            DataChunk(stream: 1, offset: 0, bytes: Array(repeating: 1, count: DataChunk.maximumBytes + 1))
        )
        #expect(throws: FrameError.payloadTooLarge(kind: .rpc, size: Frame.maximumRPCBytes + 1)) { try rpc.validate() }
        #expect(throws: FrameError.payloadTooLarge(kind: .data, size: DataChunk.maximumBytes + 1)) {
            try data.validate()
        }
        for frame in [rpc, data] {
            var decoder = FrameDecoder()
            decoder.append(frame.encoded)
            #expect(throws: FrameError.self) { try decoder.next() }
        }
    }

    @Test func tooLongFrameFailsFromItsHeaderAlone() {
        var decoder = FrameDecoder()
        decoder.append(header(length: Frame.maximumLength + 1, kind: 0x02))
        #expect(throws: FrameError.tooLong(length: Frame.maximumLength + 1)) { try decoder.next() }
    }

    @Test func emptyFrameFails() {
        var decoder = FrameDecoder()
        decoder.append([0, 0, 0, 0])
        #expect(throws: FrameError.empty) { try decoder.next() }
    }

    @Test func unknownKindFailsBeforeItsPayloadArrives() {
        var decoder = FrameDecoder()
        decoder.append(header(length: 100, kind: 0x06))
        #expect(throws: FrameError.unknownKind(0x06)) { try decoder.next() }
    }

    @Test(arguments: [(FrameKind.data, 16), (.credit, 11), (.credit, 13), (.ping, 15), (.pong, 17)])
    func malformedFixedPayloadsFail(kind: FrameKind, size: Int) {
        var decoder = FrameDecoder()
        decoder.append(header(length: 1 + size, kind: kind.rawValue) + Array(repeating: 0, count: size))
        #expect(throws: FrameError.malformed(kind: kind, size: size)) { try decoder.next() }
    }

    @Test func partialFrameWaitsForTheRest() throws {
        let bytes = Self.samples[1].encoded
        var decoder = FrameDecoder()
        decoder.append(bytes.dropLast())
        #expect(try decoder.next() == nil)
        decoder.append(bytes.suffix(1))
        #expect(try decoder.next() == Self.samples[1])
    }

    @Test func unknownDataFlagsAreKept() throws {
        let frame = Frame.data(DataChunk(stream: 1, offset: 0, flags: DataFlags(rawValue: 0x80), bytes: [1]))
        var decoder = FrameDecoder()
        decoder.append(frame.encoded)
        #expect(try decoder.next() == frame)
    }

    @Test func retiredKindsAreNotReused() {
        #expect(FrameKind.known.isDisjoint(with: FrameKind.retired))
    }

    private func header(length: Int, kind: UInt8) -> [UInt8] {
        withUnsafeBytes(of: UInt32(length).bigEndian, Array.init) + [kind]
    }
}
