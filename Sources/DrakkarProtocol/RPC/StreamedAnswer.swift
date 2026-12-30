#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The answer of a call whose result can outgrow an RPC frame: the result's JSON comes on the stream
/// it names, the host's bytes under the connection's credits.
package struct StreamedAnswer: Codable, Hashable, Sendable, OpensStream {
    package var streamId: UInt32

    package init(streamId: UInt32) {
        self.streamId = streamId
    }

    /// The most bytes a result read whole may have, far over the largest a host sends: a stream that runs past
    /// them would take the client's memory.
    package static let byteLimit = 512 << 20

    /// Reads a streamed result to its `end` and decodes it.
    ///
    /// A result whose `end` came is whole: it is returned even when the task was cancelled meanwhile.
    ///
    /// - Parameters:
    ///   - type: The result's type.
    ///   - stream: The stream the answer opened.
    ///   - limit: The most bytes the result may have.
    /// - Returns: The result.
    /// - Throws: `HostError.offline` when the connection ends first, `cancelled` when the task is cancelled
    ///   first, `refused(.tooLarge)` as soon as the bytes outgrow `limit`, `internal` when they do not decode as
    ///   `type`.
    package static func read<Result: Decodable>(
        _ type: Result.Type,
        from stream: InboundStream,
        byteLimit limit: Int = StreamedAnswer.byteLimit
    ) async throws(HostError) -> Result {
        let bytes = try await readBytes(from: stream, byteLimit: limit)
        do {
            return try RPCCoding.decoder.decode(type, from: Data(bytes))
        } catch {
            throw .internal
        }
    }

    package static func readBytes(from stream: InboundStream, byteLimit limit: Int) async throws(HostError) -> [UInt8] {
        var bytes: [UInt8] = []
        var ended = false
        var dropped = false
        var tooLarge = false
        do {
            for try await chunk in stream {
                guard bytes.count + chunk.bytes.count <= limit else {
                    // Leaving the iteration lets the stream go: what else comes is not kept.
                    tooLarge = true
                    break
                }
                bytes += chunk.bytes
                await stream.processed(chunk)
                if chunk.flags.contains(.end) { ended = true }
            }
        } catch {
            dropped = true
        }
        if tooLarge { throw .refused(.tooLarge) }
        // An iteration cancelled stops early without throwing: what came is not the whole result.
        guard ended else { throw dropped || !Task.isCancelled ? .offline : .cancelled }
        return bytes
    }

    /// Reads the streamed outcome of a change, as ``read(_:from:)`` does a result.
    ///
    /// The host ran the change whatever became of its answer, so one cut short is not taken for a change that
    /// did not happen.
    ///
    /// - Parameters:
    ///   - type: The outcome's type.
    ///   - stream: The stream the answer opened.
    /// - Returns: The outcome.
    /// - Throws: `HostError.outcomeUnknown` when the connection ends or the task is cancelled before the `end`,
    ///   `refused(.tooLarge)` past ``byteLimit``, `internal` when the bytes do not decode as `type`.
    package static func readOutcome<Result: Decodable>(_ type: Result.Type, from stream: InboundStream)
        async throws(HostError) -> Result
    {
        do {
            return try await read(type, from: stream)
        } catch .offline, .cancelled {
            throw .outcomeUnknown
        }
    }

    /// Cuts a result's JSON into the chunks of `stream`, the last flagged `end`, one at a time as they are
    /// sent: a large result is never copied into chunks all at once.
    ///
    /// - Parameters:
    ///   - bytes: The result's JSON.
    ///   - stream: The stream id.
    /// - Returns: At least one chunk.
    package static func chunks(of bytes: [UInt8], on stream: UInt32) -> Chunks {
        Chunks(bytes: bytes, stream: stream)
    }

    /// The chunks of a result, made as they are asked for.
    package struct Chunks: Sequence, Sendable {
        let bytes: [UInt8]
        let stream: UInt32

        package func makeIterator() -> Iterator {
            Iterator(bytes: bytes, stream: stream)
        }

        package struct Iterator: IteratorProtocol {
            let bytes: [UInt8]
            let stream: UInt32
            private var offset = 0
            private var done = false

            init(bytes: [UInt8], stream: UInt32) {
                self.bytes = bytes
                self.stream = stream
            }

            package mutating func next() -> DataChunk? {
                guard !done else { return nil }
                let end = Swift.min(offset + DataChunk.maximumBytes, bytes.count)
                let chunk = DataChunk(
                    stream: stream,
                    offset: UInt64(offset),
                    flags: end == bytes.count ? .end : [],
                    bytes: Array(bytes[offset..<end])
                )
                offset = end
                done = end == bytes.count
                return chunk
            }
        }
    }
}
