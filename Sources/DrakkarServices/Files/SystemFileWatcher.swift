import CoreServices
import Foundation

/// `FileWatcher` on FSEvents for trees and a `DispatchSource` for single files.
package struct SystemFileWatcher: FileWatcher {
    package init() {}

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        AsyncStream { continuation in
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
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                    latency.timeInterval,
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

    package func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        AsyncThrowingStream { continuation in
            let path = file.path(percentEncoded: false)
            let descriptor = open(path, O_RDONLY)
            guard descriptor >= 0 else {
                continuation.finish(throwing: FileWatchError.cannotOpen(path: path, errno: errno))
                return
            }
            let queue = DispatchQueue(label: "dev.drakkar.file-appends")
            let follower = AppendFollower(
                descriptor: descriptor,
                path: path,
                offset: offset,
                continuation: continuation
            )
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.extend, .write, .delete, .rename],
                queue: queue
            )
            source.setEventHandler { [weak source] in
                guard let source else { return }
                follower.readNew()
                if !source.data.isDisjoint(with: [.delete, .rename]) {
                    continuation.finish()
                    source.cancel()
                }
            }
            source.setCancelHandler {
                close(descriptor)
            }
            continuation.onTermination = { _ in source.cancel() }
            queue.async {
                follower.readNew()
            }
            source.resume()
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

// @unchecked: `offset` is mutable, and every call to `readNew()` happens on the
// serial queue of the dispatch source that owns this follower.
/// Reader of new bytes of one file.
private final class AppendFollower: @unchecked Sendable {
    private static let chunkSize = 1 << 20

    private let descriptor: Int32
    private let path: String
    private var offset: UInt64
    private let continuation: AsyncThrowingStream<FileAppend, any Error>.Continuation

    init(
        descriptor: Int32,
        path: String,
        offset: UInt64,
        continuation: AsyncThrowingStream<FileAppend, any Error>.Continuation
    ) {
        self.descriptor = descriptor
        self.path = path
        self.offset = offset
        self.continuation = continuation
    }

    func readNew() {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            continuation.finish(
                throwing: FileWatchError.readFailed(path: path, reason: String(cString: strerror(errno)))
            )
            return
        }
        let size = UInt64(info.st_size)
        if size < offset {
            offset = 0
            continuation.yield(.truncated)
        }
        while offset < size {
            let length = Int(min(UInt64(Self.chunkSize), size - offset))
            var buffer = Data(count: length)
            let read = buffer.withUnsafeMutableBytes { bytes in
                pread(descriptor, bytes.baseAddress, length, off_t(offset))
            }
            guard read > 0 else {
                if read < 0 {
                    continuation.finish(
                        throwing: FileWatchError.readFailed(path: path, reason: String(cString: strerror(errno)))
                    )
                }
                return
            }
            buffer.count = read
            continuation.yield(.appended(buffer, offset: offset))
            offset += UInt64(read)
        }
    }
}

extension FileEvent.Flags {
    init(fsEvents raw: FSEventStreamEventFlags) {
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
