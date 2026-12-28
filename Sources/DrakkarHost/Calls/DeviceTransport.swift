import DrakkarProtocol
import Synchronization

/// Tells which streams went out whole: `FrameConnection` lets a writer go while the end of its answer is still queued.
final class DeviceTransport: HostTransport {
    let sentStreams: AsyncStream<UInt32>
    private let sent: AsyncStream<UInt32>.Continuation
    private let base: any HostTransport
    private let decoder = Mutex(FrameDecoder())

    init(_ base: any HostTransport) {
        self.base = base
        (sentStreams, sent) = AsyncStream.makeStream()
    }

    deinit {
        sent.finish()
    }

    var incoming: AsyncStream<[UInt8]> { base.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        try await base.send(bytes)
        for stream in ended(by: bytes) { sent.yield(stream) }
    }

    func close() async {
        sent.finish()
        await base.close()
    }

    private func ended(by bytes: [UInt8]) -> [UInt32] {
        decoder.withLock { decoder in
            decoder.append(bytes)
            var streams: [UInt32] = []
            while let frame = try? decoder.next() {
                if case .data(let chunk) = frame, chunk.flags.contains(.end) { streams.append(chunk.stream) }
            }
            return streams
        }
    }
}
