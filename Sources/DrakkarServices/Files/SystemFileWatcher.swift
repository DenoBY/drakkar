import DrakkarModel
import Foundation

/// `FileWatcher` on the machine's folder watcher for trees and a `DispatchSource` for single files.
package struct SystemFileWatcher: FileWatcher {
    private let folders: any FolderWatcher

    /// Creates the watcher; `folders` follows trees: FSEvents of this Mac's platform.
    package init(folders: any FolderWatcher) {
        self.folders = folders
    }

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        folders.changes(under: root, latency: latency)
    }

    package func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        AsyncThrowingStream { continuation in
            let path = file.path(percentEncoded: false)
            let descriptor = open(path, O_RDONLY | O_CLOEXEC)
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
