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

    /// Reads a streamed result to its `end` and decodes it.
    ///
    /// - Parameters:
    ///   - type: The result's type.
    ///   - stream: The stream the answer opened.
    /// - Returns: The result.
    /// - Throws: `HostError.offline` when the connection ends first, `cancelled` when the task is cancelled,
    ///   `internal` when the bytes do not decode as `type`.
    package static func read<Result: Decodable>(_ type: Result.Type, from stream: InboundStream)
        async throws(HostError) -> Result
    {
        var bytes: [UInt8] = []
        var ended = false
        do {
            for try await chunk in stream {
                bytes += chunk.bytes
                await stream.processed(chunk)
                if chunk.flags.contains(.end) { ended = true }
            }
        } catch {
            throw .offline
        }
        // An iteration cancelled stops early without throwing: what came is not the whole result.
        if Task.isCancelled { throw .cancelled }
        guard ended else { throw .offline }
        do {
            return try RPCCoding.decoder.decode(type, from: Data(bytes))
        } catch {
            throw .internal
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
