import CoreServices
import DrakkarModel
import Foundation

/// ``FolderWatcher`` on FSEvents: how this Mac's host follows folders.
package struct FSEventsWatcher: FolderWatcher {
    package init() {}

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
        return AsyncStream { continuation in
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
                    [root.path(percentEncoded: false)] as CFArray,
                    since,
                    Self.seconds(latency),
                    flags
                )
            else {
                // The context's release callback is not called when creation fails.
                Unmanaged<EventSink>.fromOpaque(info).release()
                continuation.finish()
                return
            }
            let handle = EventStream(stream)
            FSEventStreamSetDispatchQueue(stream, handle.queue)
            FSEventStreamStart(stream)
            continuation.onTermination = { _ in handle.stop() }
        }
    }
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

    init(_ stream: FSEventStreamRef) {
        self.stream = stream
    }

    func stop() {
        queue.async { [self] in
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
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
