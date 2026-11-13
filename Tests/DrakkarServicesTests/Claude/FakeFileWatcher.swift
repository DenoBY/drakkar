import DrakkarModel
import Foundation
import Synchronization

@testable import DrakkarServices

/// File watcher whose events the test sends by hand.
final class FakeFileWatcher: FileWatcher {
    private let changeStreams = Mutex<[AsyncStream<[FileEvent]>.Continuation]>([])
    private struct Follow {
        var file: URL
        var offset: UInt64
        var continuation: AsyncThrowingStream<FileAppend, any Error>.Continuation
    }

    private let appendStreams = Mutex<[Follow]>([])
    private let ended = Mutex((changes: 0, follows: 0))

    /// Roots passed to `changes(under:latency:)`.
    let watchedRoots = Mutex<[URL]>([])

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        watchedRoots.withLock { $0.append(root) }
        let (stream, continuation) = AsyncStream.makeStream(of: [FileEvent].self)
        continuation.onTermination = { [weak self] _ in self?.ended.withLock { $0.changes += 1 } }
        changeStreams.withLock { $0.append(continuation) }
        return stream
    }

    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: FileAppend.self, throwing: (any Error).self)
        continuation.onTermination = { [weak self] _ in self?.ended.withLock { $0.follows += 1 } }
        appendStreams.withLock { $0.append(Follow(file: file, offset: offset, continuation: continuation)) }
        return stream
    }

    /// Number of `changes` streams opened so far.
    var changeStreamCount: Int {
        changeStreams.withLock { $0.count }
    }

    /// Number of `changes` streams their consumer let go of.
    var endedChangeStreamCount: Int {
        ended.withLock { $0.changes }
    }

    /// Number of `appends` streams their consumer let go of.
    var endedFollowCount: Int {
        ended.withLock { $0.follows }
    }

    /// File and offset of every `appends` call so far.
    var follows: [(URL, UInt64)] {
        appendStreams.withLock { $0.map { ($0.file, $0.offset) } }
    }

    /// Sends `events` to every open `changes` stream.
    func send(_ events: [FileEvent]) {
        for continuation in changeStreams.withLock({ $0 }) {
            continuation.yield(events)
        }
    }

    /// Sends `append` to every open `appends` stream.
    func send(_ append: FileAppend) {
        for follow in appendStreams.withLock({ $0 }) {
            follow.continuation.yield(append)
        }
    }
}
