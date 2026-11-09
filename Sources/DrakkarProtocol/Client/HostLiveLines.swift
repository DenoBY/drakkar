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
    ///   - buffering: What the lines keep while the consumer is behind: the newest for a stream of the latest
    ///     state, every line for one whose lines build on those before.
    ///   - opened: Told each time the stream opens, the first time too: what the host sends next starts anew.
    /// - Returns: The lines; the stream ends when the host ends it. A line that cannot be read ends the host's stream,
    ///   which opens again: its first line is the whole state.
    static func lines<Call: NamedCall, Line: Decodable & Sendable>(
        of call: Call,
        stop: Call,
        as type: Line.Type,
        on client: HostClient,
        buffering: AsyncStream<Line>.Continuation.BufferingPolicy,
        opened: @escaping @Sendable () -> Void = {}
    ) -> AsyncStream<Line> {
        let (lines, continuation) = AsyncStream.makeStream(of: Line.self, bufferingPolicy: buffering)
        let watch = WatchState()
        let task = Task {
            var delay = firstRetryDelay
            while watch.beginOpening() {
                do throws(HostError) {
                    let stream = try await client.open(
                        RPCMethod<Call, StreamedAnswer>(call.method, changesState: false),
                        call
                    )
                    .stream
                    guard watch.opened() else {
                        await end(stop, on: client)
                        return
                    }
                    opened()
                    delay = firstRetryDelay
                    switch await read(stream, as: type, into: continuation) {
                    case .ended:
                        // The host ended the stream: what it follows can no longer be followed.
                        continuation.finish()
                        return
                    case .unreadable:
                        // What came after the line would build on what the client lacks.
                        await end(stop, on: client)
                    case .dropped:
                        break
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

    /// How the reading of a stream ended.
    enum ReadEnd {
        /// The host ended the stream.
        case ended
        /// The connection dropped first.
        case dropped
        /// A line could not be read.
        case unreadable
    }

    /// Reads the lines of a stream, a JSON value a line, into `continuation`.
    static func read<Line: Decodable & Sendable>(
        _ stream: InboundStream,
        as type: Line.Type,
        into continuation: AsyncStream<Line>.Continuation
    ) async -> ReadEnd {
        var line: [UInt8] = []
        let decoder = RPCCoding.decoder
        do {
            for try await chunk in stream {
                var start = chunk.bytes.startIndex
                while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    line += chunk.bytes[start..<newline]
                    start = newline + 1
                    guard let value = try? decoder.decode(type, from: Data(line)) else { return .unreadable }
                    continuation.yield(value)
                    line = []
                }
                line += chunk.bytes[start...]
                if chunk.flags.contains(.end) { return .ended }
            }
            return .dropped
        } catch {
            return .dropped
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
