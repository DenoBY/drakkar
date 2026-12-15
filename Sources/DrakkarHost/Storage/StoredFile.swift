import DrakkarLocalFiles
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

/// A file of the host's, read whole and written in one step, 0600: what these files hold quotes code, which may hold
/// keys.
///
/// Drakkar's own JSON data goes through ``VersionedFile``; this writes the bytes of the rest.
enum StoredFile {
    /// Why a file could not be read or written, in the C library's words.
    struct Failure: Error {
        var reason: String
    }

    /// The contents of `file`, `nil` when there is none.
    ///
    /// - Throws: ``Failure`` when it cannot be read.
    static func read(_ file: URL) throws(Failure) -> Data? {
        let descriptor = open(file.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure(reason: ErrorText.of(errno: errno))
        }
        do {
            return try Descriptor(descriptor).rest()
        } catch {
            throw Failure(reason: ErrorText.of(error))
        }
    }

    /// Replaces `file` with `data` through ``AtomicFile``, the file 0600 (or `mode`) from its creation on, making
    /// its folder when needed.
    ///
    /// - Parameters:
    ///   - data: The new content.
    ///   - file: The file.
    ///   - mode: Its mode; `nil` keeps the mode of the file it replaces, a new one gets what the umask gives.
    ///   - temporaryFolder: Where the temporary file goes instead, on the same volume, such as out of a folder
    ///     another process checks.
    /// - Throws: ``Failure``.
    static func write(_ data: Data, to file: URL, mode: mode_t? = 0o600, temporaryFolder: URL? = nil) throws(Failure) {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try AtomicFile.write(data, to: file, mode: mode, temporaryFolder: temporaryFolder)
        } catch {
            throw Failure(reason: ErrorText.of(error))
        }
    }

    /// Removes `file`; one that is not there is no failure.
    ///
    /// - Throws: ``Failure``.
    static func remove(_ file: URL) throws(Failure) {
        guard unlink(file.path(percentEncoded: false)) == 0 || errno == ENOENT else {
            throw Failure(reason: ErrorText.of(errno: errno))
        }
    }
}

extension StoredFile.Failure: UserFacingError {
    var sentence: String { reason }
}
