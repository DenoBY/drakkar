import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call that names its method, as the calls of a group do.
protocol NamedCall: Codable, Sendable {
    /// The method's name.
    var method: String { get }
}

/// The lines of a live stream a host keeps open after its answer, such as a watch: opened again after the
/// connection drops, until the host ends it or the consumer lets it go.
enum HostLiveLines {
    /// The pause before the stream opens again after a failure, and the longest it grows to.
    static let firstRetryDelay = Duration.milliseconds(100)
    static let longestRetryDelay = Duration.seconds(5)

    /// Opens `call` on `client` and yields each line of its stream decoded as `Line`.
    ///
    /// - Parameters:
    ///   - call: The call that opens the stream; it names the stream's id.
    ///   - stop: The call that ends the stream on the host once the consumer lets it go.
    ///   - type: What a line holds.
    ///   - client: The machine's client.
    ///   - opened: Told each time the stream opens, the first time too: what the host sends next starts anew.
    /// - Returns: The lines; the stream ends when the host ends it.
    static func lines<Call: NamedCall, Line: Decodable & Sendable>(
        of call: Call,
        stop: Call,
        as type: Line.Type,
        on client: HostClient,
        opened: @escaping @Sendable () -> Void = {}
    ) -> AsyncStream<Line> {
        let (lines, continuation) = AsyncStream.makeStream(of: Line.self)
        let watch = WatchState()
        let task = Task {
            var delay = firstRetryDelay
            while watch.beginOpening() {
                do throws(HostError) {
                    let stream = try await client.open(RPCMethod<Call, StreamedAnswer>(call.method, changesState: false), call)
                        .stream
                    guard watch.opened() else {
                        await end(stop, on: client)
                        return
                    }
                    opened()
                    delay = firstRetryDelay
                    if await read(stream, as: type, into: continuation) {
                        // The host ended the stream: what it follows can no longer be followed.
                        continuation.finish()
                        return
                    }
                } catch {
                    // Not connected yet, or the host refused: try again after the pause.
                }
                guard watch.paused() else { return }
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, longestRetryDelay)
            }
        }
        continuation.onTermination = { _ in
            switch watch.stop() {
            case .watching:
                Task {
                    await end(stop, on: client)
                    // The host ends the stream once it stopped; the read must not wait for that end.
                    task.cancel()
                }
            case .paused: task.cancel()
            case .opening, .stopped: break
            }
        }
        return lines
    }

    /// Reads the lines of a stream, a JSON value a line, into `continuation`.
    ///
    /// - Returns: True when the host ended the stream, false when the connection dropped first.
    private static func read<Line: Decodable & Sendable>(
        _ stream: InboundStream,
        as type: Line.Type,
        into continuation: AsyncStream<Line>.Continuation
    ) async -> Bool {
        var line: [UInt8] = []
        do {
            for try await chunk in stream {
                var start = chunk.bytes.startIndex
                while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    line += chunk.bytes[start..<newline]
                    start = newline + 1
                    if let value = try? RPCCoding.decoder.decode(type, from: Data(line)) {
                        continuation.yield(value)
                    }
                    line = []
                }
                line += chunk.bytes[start...]
                if chunk.flags.contains(.end) { return true }
            }
            return false
        } catch {
            return false
        }
    }

    private static func end<Call: NamedCall>(_ stop: Call, on client: HostClient) async {
        _ = try? await client.call(RPCMethod<Call, Empty>(stop.method, changesState: false), stop)
    }
}

/// Where a live stream is, so that the consumer's end stops it whatever it is doing.
final class WatchState: Sendable {
    enum Phase {
        /// Between attempts, sleeping.
        case paused
        /// The call is on its way: the answer decides.
        case opening
        case watching
        case stopped
    }

    let id = UUID()
    private let phase = Mutex(Phase.paused)

    /// Moves to opening; false once stopped.
    func beginOpening() -> Bool {
        phase.withLock { phase in
            guard phase != .stopped else { return false }
            phase = .opening
            return true
        }
    }

    /// Moves to watching; false when the consumer stopped meanwhile, and the new stream must go.
    func opened() -> Bool {
        phase.withLock { phase in
            guard phase != .stopped else { return false }
            phase = .watching
            return true
        }
    }

    /// Moves to paused; false once stopped.
    func paused() -> Bool {
        phase.withLock { phase in
            guard phase != .stopped else { return false }
            phase = .paused
            return true
        }
    }

    /// Stops the stream and tells what it was doing.
    func stop() -> Phase {
        phase.withLock { phase in
            defer { phase = .stopped }
            return phase
        }
    }
}
