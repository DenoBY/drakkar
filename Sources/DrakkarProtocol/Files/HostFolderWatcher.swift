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
///
/// The stream holds at most ``bufferedBatchLimit`` batches for a consumer that is behind, and takes no line longer
/// than ``HostLiveLines/lineByteLimit``: what it leaves out comes as one rescan of the root, as the host does with
/// the events of a client that does not read.
///
/// It watches only for a project (``serving(project:)``), in the project's places: the host refuses a watch
/// otherwise.
package struct HostFolderWatcher: FolderWatcher {
    private let client: HostClient
    /// The root of the project the watches serve, which every watch names.
    private var project: String?

    /// The pause before the watch opens again after a failure, and the longest it grows to.
    static let firstRetryDelay = Duration.milliseconds(100)
    static let longestRetryDelay = Duration.seconds(5)
    /// The most batches the stream holds for its consumer.
    static let bufferedBatchLimit = 16

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    package func serving(project root: URL) -> HostFolderWatcher {
        var watcher = self
        watcher.project = root.path(percentEncoded: false)
        return watcher
    }

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        let (events, continuation) = AsyncStream.makeStream(
            of: [FileEvent].self,
            bufferingPolicy: .bufferingNewest(Self.bufferedBatchLimit)
        )
        let rescan = [FileEvent(path: root.path(percentEncoded: false), flags: .mustRescan)]
        let watch = WatchState()
        let client = client
        let call = FilesCall.watch(
            root: root,
            latencyMilliseconds: Int((latency / .milliseconds(1)).rounded()),
            id: watch.id,
            project: project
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
                    Self.tell(rescan, to: continuation, rescan: rescan)
                    switch await Self.read(opened.stream, into: continuation, rescan: rescan) {
                    case .ended(told: true):
                        // The host ended the watch: the folder can no longer be followed.
                        continuation.finish()
                        return
                    case .ended(told: false):
                        // Ended before it told anything, as when the host's last watch was taken between its check
                        // and the start: opened again after a pause that grows, as after a refusal.
                        break
                    case .dropped:
                        delay = Self.firstRetryDelay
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

    /// How the read of a watch's stream ended.
    enum ReadEnd: Equatable {
        /// The host ended the stream, after telling a batch or before telling any.
        case ended(told: Bool)
        /// The connection dropped first.
        case dropped
    }

    /// Reads the batches of a watch's stream, a JSON array a line, into `continuation`.
    ///
    /// - Parameters:
    ///   - stream: The watch's stream.
    ///   - continuation: Where the batches go, as ``tell(_:to:rescan:)`` puts them.
    ///   - rescan: The batch that stands for the events left out: a rescan of the root.
    ///   - lineLimit: The most bytes a line may have; a longer one comes as `rescan`.
    /// - Returns: How the read ended.
    static func read(
        _ stream: InboundStream,
        into continuation: AsyncStream<[FileEvent]>.Continuation,
        rescan: [FileEvent],
        lineLimit: Int = HostLiveLines.lineByteLimit
    ) async -> ReadEnd {
        var line: [UInt8] = []
        var tooLong = false
        var told = false
        do {
            for try await chunk in stream {
                var start = chunk.bytes.startIndex
                while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    tooLong = tooLong || line.count + (newline - start) > lineLimit
                    if !tooLong { line += chunk.bytes[start..<newline] }
                    start = newline + 1
                    if tooLong {
                        tell(rescan, to: continuation, rescan: rescan)
                        told = true
                    } else if let batch = try? RPCCoding.decoder.decode([FileEvent].self, from: Data(line)) {
                        tell(batch, to: continuation, rescan: rescan)
                        told = true
                    }
                    line = []
                    tooLong = false
                }
                tooLong = tooLong || line.count + (chunk.bytes.endIndex - start) > lineLimit
                if tooLong { line = [] } else { line += chunk.bytes[start...] }
                if chunk.flags.contains(.end) { return .ended(told: told) }
            }
            return .dropped
        } catch {
            return .dropped
        }
    }

    /// Yields `batch` to `continuation`, which holds the newest batches; when that drops one, `rescan` follows, so
    /// that the consumer reads everything again after what it missed.
    static func tell(
        _ batch: [FileEvent],
        to continuation: AsyncStream<[FileEvent]>.Continuation,
        rescan: [FileEvent]
    ) {
        guard case .dropped = continuation.yield(batch), batch != rescan else { return }
        // Its own yield may drop another older batch: the rescan is still the newest.
        continuation.yield(rescan)
    }

    private static func unwatch(_ id: UUID, on client: HostClient) async {
        let call = FilesCall.unwatch(id: id)
        _ = try? await client.call(RPCMethod<FilesCall, Empty>(call.method, changesState: false), call)
    }
}
