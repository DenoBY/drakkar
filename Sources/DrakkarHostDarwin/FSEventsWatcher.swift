import CoreServices
import DrakkarModel
import Foundation
import Synchronization

/// ``FolderWatcher`` on FSEvents: how this Mac's host follows folders.
package struct FSEventsWatcher: FolderWatcher {
    private static let log = DrakkarLog(.host)
    private static let longestRetry = Duration.seconds(5)

    package typealias Stopped = @Sendable () -> Void

    private let admit: @Sendable () -> Stopped?
    private let firstRetry: Duration

    package init() {
        self.init { {} }
    }

    /// Creates a watcher that starts a stream only when `admit` gives what to call once it stopped, so a test refuses or
    /// counts them, and tries again after `firstRetry`, twice as long after each refusal.
    package init(firstRetry: Duration = .milliseconds(100), admit: @escaping @Sendable () -> Stopped?) {
        self.firstRetry = firstRetry
        self.admit = admit
    }

    /// A duration in seconds, as FSEvents takes its latency.
    private static func seconds(_ duration: Duration) -> CFTimeInterval {
        let (seconds, attoseconds) = duration.components
        return CFTimeInterval(seconds) + CFTimeInterval(attoseconds) / 1e18
    }

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        // From the last event of now, not "since now": FSEvents starts delivering a moment after the stream starts,
        // later on a loaded Mac, and what changed meanwhile comes from its history. So the tree is followed from the
        // moment this returns, as ``FolderWatcher`` promises.
        let since = FSEventsGetCurrentEventId()
        let path = root.path(percentEncoded: false)
        let (admit, firstRetry) = (admit, firstRetry)
        return AsyncStream { continuation in
            let start = { () -> EventStream? in
                guard let stopped = admit() else { return nil }
                let stream = Self.start(path, since: since, latency: latency, into: continuation, stopped: stopped)
                if stream == nil { stopped() }
                return stream
            }
            if let stream = start() {
                continuation.onTermination = { _ in stream.stop() }
                return
            }
            // FSEvents starts 512 streams a process and refuses the next until one stops: the watch starts once it
            // can, and its history since the call tells what changed meanwhile.
            Self.log.error("FSEvents started no stream; trying again", detail: path)
            let late = Mutex(LateStart())
            let retry = Task {
                var pause = firstRetry
                while (try? await Task.sleep(for: pause)) != nil {
                    if let stream = start() {
                        let endedMeanwhile = late.withLock { late in
                            late.stream = stream
                            return late.ended
                        }
                        if endedMeanwhile { stream.stop() }
                        return
                    }
                    pause = min(pause * 2, Self.longestRetry)
                }
            }
            continuation.onTermination = { _ in
                retry.cancel()
                late.withLock { late in
                    late.ended = true
                    return late.stream
                }?.stop()
            }
        }
    }

    /// Starts a stream of the changes under `path` since `since`, `nil` when FSEvents makes or starts none.
    private static func start(
        _ path: String,
        since: FSEventStreamEventId,
        latency: Duration,
        into continuation: AsyncStream<[FileEvent]>.Continuation,
        stopped: @escaping Stopped
    ) -> EventStream? {
        let info = Unmanaged.passRetained(EventSink(continuation)).toOpaque()
        var context = FSEventStreamContext(
            version: 0,
            info: info,
            retain: nil,
            release: { info in
                if let info { Unmanaged<EventSink>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
        )
        guard
            let stream = FSEventStreamCreate(
                nil,
                { _, info, count, paths, flags, _ in
                    guard let info else { return }
                    Unmanaged<EventSink>.fromOpaque(info).takeUnretainedValue()
                        .deliver(count: count, paths: paths, flags: flags)
                },
                &context,
                [path] as CFArray,
                since,
                Self.seconds(latency),
                flags
            )
        else {
            // The context's release callback is not called when creation fails.
            Unmanaged<EventSink>.fromOpaque(info).release()
            return nil
        }
        let handle = EventStream(stream, stopped: stopped)
        FSEventStreamSetDispatchQueue(stream, handle.queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return handle
    }
}

/// A stream that started after its watch was asked for, and whether the watch ended before it did.
private struct LateStart {
    var stream: EventStream?
    var ended = false
}

/// Target of the FSEvents callback.
private final class EventSink: Sendable {
    private let continuation: AsyncStream<[FileEvent]>.Continuation

    init(_ continuation: AsyncStream<[FileEvent]>.Continuation) {
        self.continuation = continuation
    }

    func deliver(count: Int, paths: UnsafeMutableRawPointer, flags: UnsafePointer<FSEventStreamEventFlags>) {
        // With kFSEventStreamCreateFlagUseCFTypes the paths come as a CFArray of CFString.
        let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
        var events: [FileEvent] = []
        events.reserveCapacity(count)
        for index in 0..<count {
            // The end of the history replayed since the stream's start names no change.
            if flags[index] & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
            guard let path = array[index] as? String else { continue }
            events.append(FileEvent(path: path, flags: FileEvent.Flags(fsEvents: flags[index])))
        }
        if !events.isEmpty {
            continuation.yield(events)
        }
    }
}

// @unchecked: the stream reference is not Sendable; it is only used in `stop()`,
// which runs once on `queue`, the queue that delivers the stream's events.
/// Owner of a running FSEvents stream.
private final class EventStream: @unchecked Sendable {
    let queue = DispatchQueue(label: "dev.drakkar.fsevents")
    private let stream: FSEventStreamRef
    private let stopped: FSEventsWatcher.Stopped

    init(_ stream: FSEventStreamRef, stopped: @escaping FSEventsWatcher.Stopped) {
        self.stream = stream
        self.stopped = stopped
    }

    func stop() {
        queue.async { [self] in
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            stopped()
        }
    }
}

extension FileEvent.Flags {
    fileprivate init(fsEvents raw: FSEventStreamEventFlags) {
        func has(_ flag: Int) -> Bool { raw & FSEventStreamEventFlags(flag) != 0 }
        var flags: FileEvent.Flags = []
        if has(kFSEventStreamEventFlagItemCreated) { flags.insert(.created) }
        if has(kFSEventStreamEventFlagItemRemoved) { flags.insert(.removed) }
        if has(kFSEventStreamEventFlagItemRenamed) { flags.insert(.renamed) }
        if has(kFSEventStreamEventFlagItemModified) || has(kFSEventStreamEventFlagItemInodeMetaMod) {
            flags.insert(.modified)
        }
        if has(kFSEventStreamEventFlagItemIsDir) { flags.insert(.isDirectory) }
        if has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagUserDropped)
            || has(kFSEventStreamEventFlagKernelDropped) || has(kFSEventStreamEventFlagRootChanged)
        {
            flags.insert(.mustRescan)
        }
        self = flags
    }
}
