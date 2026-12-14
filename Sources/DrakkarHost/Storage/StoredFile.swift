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

/// A JSON file of the host's own data, read whole and written in one step, 0600: what these files hold quotes
/// code, which may hold keys.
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

    /// Moves a file that cannot be read to `<name>.broken.<extension>` next to it, replacing an older one, so a
    /// write does not erase what may still be fixed by hand.
    ///
    /// - Returns: False when it could not be moved.
    static func setAside(_ file: URL) -> Bool {
        let name = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension
        let broken = file.deletingLastPathComponent().appending(
            path: ext.isEmpty ? "\(name).broken" : "\(name).broken.\(ext)"
        )
        return rename(file.path(percentEncoded: false), broken.path(percentEncoded: false)) == 0
    }

    /// Encodes `value` for a file people may open: stable key order, readable layout, as the app writes its own.
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// The version a file's layout states, `nil` when it is not JSON with one.
    static func version(of data: Data) -> Int? {
        try? JSONDecoder().decode(Header.self, from: data).version
    }

    private struct Header: Decodable {
        var version: Int
    }
}

extension StoredFile.Failure: UserFacingError {
    var sentence: String { reason }
}
