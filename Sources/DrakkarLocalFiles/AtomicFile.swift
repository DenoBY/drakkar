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

/// The one writer of the app's and a host's own data files: a crash or a power cut leaves the old file or the new
/// one, never a part of either.
package enum AtomicFile {
    /// Replaces `file` with `data` whole and lasting.
    ///
    /// A temporary file is written, synced and renamed over `file`, then the folder is synced. The folder must
    /// exist; the temporary file is removed on any failure.
    ///
    /// - Parameters:
    ///   - data: The new content.
    ///   - file: The file; a link there is replaced, not followed.
    ///   - mode: Its mode, whatever the umask; `nil` keeps the mode of the file it replaces, and a new file gets what
    ///     the umask gives.
    ///   - temporaryFolder: Where the temporary file goes instead of beside `file`, on the same volume, such as out
    ///     of a folder another process watches.
    ///   - exclusive: `true` fails with `EEXIST` rather than replace a file already there.
    /// - Throws: The `POSIXError` of the call that failed.
    package static func write(
        _ data: Data,
        to file: URL,
        mode: mode_t? = nil,
        temporaryFolder: URL? = nil,
        exclusive: Bool = false
    ) throws(POSIXError) {
        let target = file.path(percentEncoded: false)
        let folder = file.deletingLastPathComponent()
        let temporary = (temporaryFolder ?? folder).appending(
            path: ".\(file.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .notDirectory
        ).path(percentEncoded: false)
        let kept = mode ?? modeOfFile(at: target)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, kept ?? 0o666)
        guard descriptor >= 0 else { throw lastError }
        do throws(POSIXError) {
            defer { close(descriptor) }
            if let kept, fchmod(descriptor, kept) != 0 { throw lastError }
            guard writeAll(data, to: descriptor) else { throw lastError }
            try sync(descriptor)
            try place(temporary, at: target, exclusive: exclusive)
        } catch {
            unlink(temporary)
            throw error
        }
        syncFolder(folder.path(percentEncoded: false))
    }

    private static var lastError: POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// The permissions of the regular file at `path`; `nil` when there is none.
    private static func modeOfFile(at path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return info.st_mode & 0o7777
    }

    /// Gets the file's data to the drive before the rename that puts it in place.
    private static func sync(_ descriptor: Int32) throws(POSIXError) {
        #if canImport(Darwin)
            // fsync on macOS leaves the data in the drive's cache, where it may land after the rename. The barrier
            // keeps that order for about a millisecond; F_FULLFSYNC would flush the drive's whole cache, ten times as
            // slow, on every save of often-written state such as state.json. A power cut may lose the last save,
            // never leave half of it.
            if fcntl(descriptor, F_BARRIERFSYNC) == 0 { return }
        #endif
        guard fsync(descriptor) == 0 else { throw lastError }
    }

    private static func place(_ temporary: String, at target: String, exclusive: Bool) throws(POSIXError) {
        guard exclusive else {
            guard rename(temporary, target) == 0 else { throw lastError }
            return
        }
        #if canImport(Darwin)
            guard renamex_np(temporary, target, UInt32(RENAME_EXCL)) == 0 else { throw lastError }
        #else
            // link(2) refuses a name that is taken, where rename(2) would replace the file.
            guard link(temporary, target) == 0 else { throw lastError }
            unlink(temporary)
        #endif
    }

    /// Makes the rename last; the file is in place by then, so a folder that can't be synced, as on some file
    /// systems, only costs that.
    private static func syncFolder(_ path: String) {
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        fsync(descriptor)
        close(descriptor)
    }
}

/// Writes all of `data`; false when a write fails, `errno` telling why.
private func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
    var offset = 0
    while offset < data.count {
        let written = data.withUnsafeBytes { buffer in
            write(descriptor, buffer.baseAddress.map { $0 + offset }, data.count - offset)
        }
        if written < 0 {
            guard errno == EINTR else { return false }
            continue
        }
        offset += written
    }
    return true
}
