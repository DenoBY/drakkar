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

/// The error a caller of ``SSHLocalCopy`` throws: what its `ssh` throws, and a local file that can't be read or
/// written.
package protocol LocalCopyFailure: Error {
    /// A local file of the copy that could not be read or written, for `reason`.
    static func local(_ reason: String) -> Self
}

extension SSHExecFailure: LocalCopyFailure {
    package static func local(_ reason: String) -> SSHExecFailure {
        SSHExecFailure(reason)
    }
}

/// The local end of an SSH connection's copy on this machine, the Mac or a server: the file an upload reads, or the
/// part file a download writes and renames into place.
///
/// The path was checked against the caller's folders before the call signed in. It is opened by descriptors from `/`
/// down, no link followed, and the folder's real path checked again, so a link swapped in meanwhile fails the copy
/// instead of leading out of those folders; `ssh` gets the open file, not its path.
package struct SSHLocalCopy {
    /// The copy, its local path and folders resolved.
    package var transfer: SSHFileTool.Transfer

    package init(transfer: SSHFileTool.Transfer) {
        self.transfer = transfer
    }

    /// This machine's temporary folders.
    package static var temporaryFolders: [String] {
        ["/tmp", FileManager.default.temporaryDirectory.path(percentEncoded: false)]
    }

    /// Resolves the links of an existing path, `nil` for one that is not there.
    package static func canonical(_ path: String) -> String? {
        PathKey.realIfPresent(URL(filePath: path))
    }

    /// Writes a download to a part file beside the file and renames it over the file once `run` succeeded, with the
    /// mode of a file it replaces.
    ///
    /// - Parameters:
    ///   - part: What tells the part file apart.
    ///   - run: Runs `ssh` with its stdout the part file.
    /// - Returns: What `ssh` gave and the bytes written.
    /// - Throws: What `run` threw; `Failure.local` when the file can't be written.
    package func download<Failure: LocalCopyFailure>(
        part: String,
        run: (Int32) async throws(Failure) -> ProcessResult
    ) async throws(Failure) -> SSHFileTool.Copied {
        let (folderPath, name) = split
        let folder = try openFolder(folderPath, creating: true).mapError { Failure.local($0.reason) }.get()
        defer { close(folder) }
        var info = stat()
        var mode: mode_t?
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT != S_IFDIR else {
                throw .local("\(transfer.localPath) is a folder: give the path of a file.")
            }
            if info.st_mode & S_IFMT == S_IFREG { mode = info.st_mode & 0o777 }
        }
        let partName = SSHFileTool.partName(of: name, part: part)
        // 0666 under the umask, as a shell's `>` makes a new file.
        let file = openat(folder, partName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard file >= 0 else { throw .local(Self.reason("can't be written", transfer.localPath)) }
        defer { close(file) }
        if let mode { fchmod(file, mode) }
        let result: ProcessResult
        do throws(Failure) {
            result = try await run(file)
        } catch {
            unlinkat(folder, partName, 0)
            throw error
        }
        guard result.succeeded else {
            unlinkat(folder, partName, 0)
            return SSHFileTool.Copied(result: result, bytes: 0)
        }
        var written = stat()
        let size = fstat(file, &written) == 0 ? Int(written.st_size) : 0
        // renameat(2) replaces the file whole, a link there too, never what the link points to.
        guard renameat(folder, partName, folder, name) == 0 else {
            let reason = Self.reason("couldn't be put in place", transfer.localPath)
            unlinkat(folder, partName, 0)
            throw .local(reason)
        }
        return SSHFileTool.Copied(result: result, bytes: size)
    }

    /// Opens the file an upload reads and gives it to `run` with its size.
    ///
    /// - Parameter run: Runs `ssh` with its stdin the file.
    /// - Returns: What `ssh` gave and the bytes read.
    /// - Throws: What `run` threw; `Failure.local` when the file can't be read.
    package func upload<Failure: LocalCopyFailure>(
        run: (Int32, Int) async throws(Failure) -> ProcessResult
    ) async throws(Failure) -> SSHFileTool.Copied {
        let (folderPath, name) = split
        let folder = try openFolder(folderPath, creating: false).mapError { Failure.local($0.reason) }.get()
        defer { close(folder) }
        // Non-blocking: a FIFO there must not hold the call; a file reads the same.
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw .local(Self.reason("can't be read", transfer.localPath)) }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw .local("\(transfer.localPath) is not a file.")
        }
        let size = Int(info.st_size)
        let result = try await run(file, size)
        return SSHFileTool.Copied(result: result, bytes: result.succeeded ? size : 0)
    }

    /// The local file's folder and name.
    private var split: (folder: String, name: String) {
        let path = transfer.localPath
        let slash = path.lastIndex(of: "/") ?? path.startIndex
        return (String(path[..<slash]), String(path[slash...].drop { $0 == "/" }))
    }

    /// Why a folder of the copy could not be opened, before the caller's error type is known.
    private struct Refusal: Error {
        var reason: String
    }

    private static let folderFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// Opens the folder `path` from `/` down with no link followed, making what is missing when `creating`, and
    /// checks that it is still in the copy's folders.
    private func openFolder(_ path: String, creating: Bool) -> Result<Int32, Refusal> {
        var folder = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        for name in path.split(separator: "/").map(String.init) where folder >= 0 {
            var next = openat(folder, name, Self.folderFlags)
            if next < 0, errno == ENOENT, creating, mkdirat(folder, name, 0o777) == 0 || errno == EEXIST {
                next = openat(folder, name, Self.folderFlags)
            }
            close(folder)
            folder = next
        }
        guard folder >= 0 else { return .failure(Refusal(reason: Self.reason("can't be opened", path))) }
        guard let real = Self.path(of: folder), transfer.roots.contains(where: { PathKey.isWithin(real, $0) }) else {
            close(folder)
            return .failure(Refusal(reason: "\(path) is no longer in the folders you may copy files in."))
        }
        return .success(folder)
    }

    /// The path the system has for the open file `descriptor`, `nil` when it gives none whole.
    private static func path(of descriptor: Int32) -> String? {
        #if canImport(Darwin)
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        #else
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let count = readlink("/proc/self/fd/\(descriptor)", &buffer, buffer.count)
            // A count that fills the buffer may be a path cut short.
            guard count > 0, count < buffer.count else { return nil }
            let bytes = buffer.prefix(count).map { UInt8(bitPattern: $0) }
        #endif
        return String(validating: bytes, as: UTF8.self)
    }

    /// A local file that failed, with the system's reason.
    private static func reason(_ what: String, _ path: String) -> String {
        "\(path) \(what): \(String(cString: strerror(errno)))."
    }
}
