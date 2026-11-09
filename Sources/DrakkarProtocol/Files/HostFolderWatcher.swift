import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``FolderWatcher`` of a machine: `files.watch` on its host.
///
/// A watch outlives the connection: when it drops, the watch opens again once the host is back. Each time it
/// opens, the first time too, the stream starts with one rescan of the root: what changed before is not told.
package struct HostFolderWatcher: FolderWatcher {
    private let client: HostClient

    /// The pause before the watch opens again after a failure, and the longest it grows to.
    static let firstRetryDelay = Duration.milliseconds(100)
    static let longestRetryDelay = Duration.seconds(5)

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        let (events, continuation) = AsyncStream.makeStream(of: [FileEvent].self)
        let watch = WatchState()
        let client = client
        let call = FilesCall.watch(
            root: root,
            latencyMilliseconds: Int((latency / .milliseconds(1)).rounded()),
            id: watch.id
        )
        let task = Task {
            var delay = Self.firstRetryDelay
            while watch.beginOpening() {
                do throws(HostError) {
                    let opened = try await client.open(
                        RPCMethod<FilesCall, StreamedAnswer>(call.method, changesState: false),
                        call
                    )
                    guard watch.opened() else {
                        await Self.unwatch(watch.id, on: client)
                        return
                    }
                    // What changed before the watch opened, the first time too, or while it was gone, is not told.
                    continuation.yield([FileEvent(path: root.path(percentEncoded: false), flags: .mustRescan)])
                    delay = Self.firstRetryDelay
                    if await Self.read(opened.stream, into: continuation) {
                        // The host ended the watch: the folder can no longer be followed.
                        continuation.finish()
                        return
                    }
                } catch {
                    // Not connected yet, or the host refused: try again after the pause.
                }
                guard watch.paused() else { return }
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, Self.longestRetryDelay)
            }
        }
        continuation.onTermination = { _ in
            switch watch.stop() {
            case .watching:
                Task {
                    await Self.unwatch(watch.id, on: client)
                    // The host ends the stream once it stopped; the read must not wait for that end.
                    task.cancel()
                }
            case .paused: task.cancel()
            case .opening, .stopped: break
            }
        }
        return events
    }

    /// Reads the batches of a watch's stream, a JSON array a line, into `continuation`.
    ///
    /// - Returns: True when the host ended the stream, false when the connection dropped first.
    private static func read(_ stream: InboundStream, into continuation: AsyncStream<[FileEvent]>.Continuation) async
        -> Bool
    {
        var line: [UInt8] = []
        do {
            for try await chunk in stream {
                var start = chunk.bytes.startIndex
                while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    line += chunk.bytes[start..<newline]
                    start = newline + 1
                    if let batch = try? RPCCoding.decoder.decode([FileEvent].self, from: Data(line)) {
                        continuation.yield(batch)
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

    private static func unwatch(_ id: UUID, on client: HostClient) async {
        let call = FilesCall.unwatch(id: id)
        _ = try? await client.call(RPCMethod<FilesCall, Empty>(call.method, changesState: false), call)
    }
}

/// Where a watch is, so that the consumer's end stops it whatever it is doing.
private final class WatchState: Sendable {
    enum Phase {
        /// Between attempts, sleeping.
        case paused
        /// `files.watch` is on its way: the answer decides.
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

    /// Moves to watching; false when the consumer stopped meanwhile, and the new watch must go.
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

    /// Stops the watch and tells what it was doing.
    func stop() -> Phase {
        phase.withLock { phase in
            defer { phase = .stopped }
            return phase
        }
    }
}
