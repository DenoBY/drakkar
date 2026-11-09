import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// ``FileFollower`` on a ``FolderWatcher`` of the file's folder: after each change there, what was appended
/// to the file since is read from its descriptor.
///
/// The file is followed by its descriptor, so a rename does not move the reading to another file: once the
/// path names another file or none, the stream ends.
package struct WatchedFileFollower: FileFollower {
    private let watcher: any FolderWatcher

    /// How long changes of the folder gather before the file is read.
    static let latency = Duration.milliseconds(50)
    private static let chunkSize = 1 << 20

    /// Follows files through `watcher`.
    package init(watcher: any FolderWatcher) {
        self.watcher = watcher
    }

    package func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        let watcher = watcher
        return AsyncThrowingStream { continuation in
            let task = Task {
                let path = file.path(percentEncoded: false)
                let descriptor = open(path, O_RDONLY | O_CLOEXEC)
                guard descriptor >= 0 else {
                    return continuation.finish(throwing: FileWatchError.cannotOpen(path: path, errno: errno))
                }
                let opened = Descriptor(descriptor)
                var info = stat()
                guard fstat(descriptor, &info) == 0 else {
                    return continuation.finish(
                        throwing: FileWatchError.readFailed(path: path, reason: FileFailure.text(errno: errno))
                    )
                }
                let identity = (device: info.st_dev, inode: info.st_ino)
                // The folder is watched before the first read: what is appended after the read comes as a change.
                let changes = watcher.changes(under: file.deletingLastPathComponent(), latency: Self.latency)
                var position = offset
                do {
                    try Self.readNew(opened, path: path, from: &position, into: continuation)
                    // Any change of the folder may be the file's: its path may be spelled another way there.
                    for await _ in changes {
                        try Self.readNew(opened, path: path, from: &position, into: continuation)
                        guard Self.names(path, device: identity.device, inode: identity.inode) else { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Reads what the file holds past `position` and moves `position` to its end; a file that got shorter is
    /// read again from its start.
    ///
    /// - Throws: ``FileWatchError/readFailed(path:reason:)``.
    private static func readNew(
        _ file: Descriptor,
        path: String,
        from position: inout UInt64,
        into continuation: AsyncThrowingStream<FileAppend, any Error>.Continuation
    ) throws(FileWatchError) {
        var info = stat()
        guard fstat(file.descriptor, &info) == 0 else {
            throw .readFailed(path: path, reason: FileFailure.text(errno: errno))
        }
        let size = UInt64(info.st_size)
        if size < position {
            position = 0
            continuation.yield(.truncated)
        }
        while position < size {
            let length = Int(min(UInt64(chunkSize), size - position))
            var bytes = [UInt8](repeating: 0, count: length)
            let read = bytes.withUnsafeMutableBytes { pread(file.descriptor, $0.baseAddress, length, off_t(position)) }
            if read < 0 {
                guard errno == EINTR else { throw .readFailed(path: path, reason: FileFailure.text(errno: errno)) }
                continue
            }
            guard read > 0 else { return }
            continuation.yield(.appended(Data(bytes.prefix(read)), offset: position))
            position += UInt64(read)
        }
    }

    /// True while `path` names the file of `device` and `inode`.
    private static func names(_ path: String, device: dev_t, inode: ino_t) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_dev == device && info.st_ino == inode
    }
}
