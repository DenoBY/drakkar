#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// What a copy of a file or folder tells as it goes (``HostPlatform/copy(_:to:event:)``).
package enum FileCopyEvent: Sendable, Hashable {
    /// A folder is about to be copied, the copied one first: ``FileCopyStep/skip`` leaves it out with all it holds.
    case folder(path: String)
    /// A file or link was copied, of `bytes` bytes.
    case copied(path: String, bytes: Int64)
    /// A file, link or folder inside the copied one could not be copied: the copy goes on without it.
    case failed(path: String, error: Int32)
}

/// What a copy does after an event.
package enum FileCopyStep: Sendable, Hashable {
    case proceed
    /// Leaves out the folder the event names.
    case skip
    /// Stops the whole copy.
    case stop
}

/// A copy of a file or folder by POSIX calls alone: folders made one by one, links copied as links, files read and
/// written with their mode and modification time; for a machine whose disk makes no clones.
package enum FileTreeCopy {
    /// Copies the bytes of an open file into another, both at their start; returns `nil` or the `errno`.
    package typealias Contents = (_ source: Int32, _ destination: Int32) -> Int32?

    /// Copies `source` to `destination` as ``HostPlatform/copy(_:to:event:)`` does.
    ///
    /// - Parameters:
    ///   - source: The path copied from.
    ///   - destination: The path copied to; it must not exist.
    ///   - event: Told of each folder, copied file and failure inside.
    ///   - contents: Copies one file's bytes: plain reads and writes unless the machine has a faster way.
    /// - Returns: `nil` when the copy went through, else the `errno` that stopped it.
    package static func copy(
        _ source: String,
        to destination: String,
        event: (FileCopyEvent) -> FileCopyStep,
        contents: Contents = readWrite
    ) -> Int32? {
        withoutActuallyEscaping(event) { event in
            withoutActuallyEscaping(contents) { contents in
                var walk = Walk(event: event, contents: contents)
                return walk.copy(Self.trimmed(source), to: Self.trimmed(destination), isTop: true)
            }
        }
    }

    /// The path without its trailing `/`, so the paths of what a folder holds have one `/` between names.
    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Copies the bytes with `read` and `write`, a mebibyte at a time.
    package static func readWrite(_ source: Int32, _ destination: Int32) -> Int32? {
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }
            if count == 0 { return nil }
            var written = 0
            while written < count {
                let step = buffer.withUnsafeBytes { bytes in
                    let rest = UnsafeRawBufferPointer(rebasing: bytes[written..<count])
                    return write(destination, rest.baseAddress, rest.count)
                }
                if step < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                written += step
            }
        }
    }

    private struct Walk {
        let event: (FileCopyEvent) -> FileCopyStep
        let contents: Contents
        var stopped = false

        /// Copies one entry; a failure inside the top one is told and left behind, the top one's is returned.
        mutating func copy(_ source: String, to destination: String, isTop: Bool) -> Int32? {
            var info = stat()
            guard lstat(source, &info) == 0 else { return failed(source, errno, isTop: isTop) }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                return copyFolder(source, to: destination, mode: info.st_mode, isTop: isTop)
            case S_IFLNK:
                guard let target = DiskFiles.linkDestination(source) else {
                    return failed(source, errno, isTop: isTop)
                }
                guard symlink(target, destination) == 0 else { return failed(source, errno, isTop: isTop) }
                return told(.copied(path: source, bytes: Int64(info.st_size)))
            case S_IFREG:
                if let error = copyFile(source, to: destination, info: info) {
                    return failed(source, error, isTop: isTop)
                }
                return told(.copied(path: source, bytes: Int64(info.st_size)))
            default:
                // Sockets, pipes and devices hold nothing a workspace could use.
                return nil
            }
        }

        private mutating func copyFolder(_ source: String, to destination: String, mode: mode_t, isTop: Bool)
            -> Int32?
        {
            switch event(.folder(path: source)) {
            case .skip: return nil
            case .stop:
                stopped = true
                return ECANCELED
            case .proceed: break
            }
            // Writable while it fills; its own mode once its entries are in.
            guard mkdir(destination, mode | S_IRWXU) == 0 else { return failed(source, errno, isTop: isTop) }
            guard let folder = opendir(source) else {
                let error = errno
                rmdir(destination)
                return failed(source, error, isTop: isTop)
            }
            var names: [String] = []
            while let entry = readdir(folder) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) { field in
                    field.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: field.pointee)) {
                        String(cString: $0)
                    }
                }
                if name != ".", name != ".." { names.append(name) }
            }
            closedir(folder)
            for name in names.sorted() {
                let error = copy(source + "/" + name, to: destination + "/" + name, isTop: false)
                if stopped { return error ?? ECANCELED }
            }
            chmod(destination, mode & 0o7777)
            return nil
        }

        private func copyFile(_ source: String, to destination: String, info: stat) -> Int32? {
            // No link followed: the walk saw a file here; one swapped for a link since is not copied through it.
            let input = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard input >= 0 else { return errno }
            defer { close(input) }
            let output = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, info.st_mode & 0o7777)
            guard output >= 0 else { return errno }
            if let error = contents(input, output) {
                close(output)
                unlink(destination)
                return error
            }
            #if canImport(Darwin)
                let times = [info.st_atimespec, info.st_mtimespec]
            #else
                let times = [info.st_atim, info.st_mtim]
            #endif
            // Best effort, as a copy whose time is now still holds the same bytes.
            _ = futimens(output, times)
            guard close(output) == 0 else { return errno }
            return nil
        }

        /// Tells an event the walk only reports; a stop answer stops it.
        private mutating func told(_ event: FileCopyEvent) -> Int32? {
            guard self.event(event) == .stop else { return nil }
            stopped = true
            return ECANCELED
        }

        private mutating func failed(_ path: String, _ error: Int32, isTop: Bool) -> Int32? {
            guard !isTop else { return error }
            return told(.failed(path: path, error: error))
        }
    }
}
