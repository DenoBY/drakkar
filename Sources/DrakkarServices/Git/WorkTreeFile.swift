import DrakkarCore
import DrakkarModel
import Foundation

/// Reads a file of the work tree that git could not merge, without following a link and in bounded memory;
/// writes its resolution the same way, only over the file it was made against.
enum WorkTreeFile {
    /// What the file says of its conflict.
    enum TextState: Equatable {
        /// A text file without conflict markers.
        case resolved
        /// A text file that still holds conflict markers.
        case marked
        /// No regular file (gone, a link, a folder, a device) or a binary one: no edit of it resolves anything.
        case unreadable
    }

    /// Bytes read at a time.
    private static let pieceSize = 1 << 20
    /// Bytes git looks at for a NUL to call a file binary.
    private static let binaryProbe = 8000

    /// Reads the whole file, as a stream, for its state.
    static func textState(at path: String) -> TextState {
        guard let handle = openRegular(path) else { return .unreadable }
        var scanner = ConflictMarkers.Scanner()
        var probed = 0
        while true {
            let piece: Data
            do {
                piece = try handle.read(upToCount: pieceSize) ?? Data()
            } catch {
                return .unreadable
            }
            if piece.isEmpty { break }
            if probed < binaryProbe {
                if piece.prefix(binaryProbe - probed).contains(0) { return .unreadable }
                probed += piece.count
            }
            scanner.feed(piece)
            if scanner.found { return .marked }
        }
        return .resolved
    }

    /// Returns true when the regular file at `path`, no larger than `limit`, holds conflict markers; a
    /// link, a folder, a missing or a larger file holds none.
    static func hasMarkers(at path: String, limit: Int) -> Bool {
        guard let handle = openRegular(path) else { return false }
        guard let size = try? handle.seekToEnd(), size <= UInt64(limit), (try? handle.seek(toOffset: 0)) != nil else {
            return false
        }
        var scanner = ConflictMarkers.Scanner()
        while let piece = try? handle.read(upToCount: pieceSize), !piece.isEmpty {
            scanner.feed(piece)
            if scanner.found { return true }
        }
        return false
    }

    /// Returns the bytes of the regular file at `path`; `nil` for a link, a folder, any other kind of file,
    /// a missing one or one that cannot be read.
    static func contents(at path: String) -> Data? {
        guard let handle = openRegular(path) else { return nil }
        return try? handle.readToEnd() ?? Data()
    }

    /// Writes `contents` over the regular file at `path`, keeping its mode, only while it still holds
    /// `expected`; with `expected` `nil`, creates it only while there is none.
    ///
    /// The file is compared and written through one descriptor opened without following a link, so only
    /// a write in the moment between the two goes unseen.
    /// - Returns: False when the file is no longer `expected`: it changed, went, or a link or another kind
    ///   of file took its place; nothing is written then.
    /// - Throws: `POSIXError` when the file could not be opened, read or written.
    static func replace(with contents: Data, expecting expected: Data?, at path: String) throws -> Bool {
        guard let expected else { return try create(contents, at: path) }
        let descriptor = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            // Gone, or a link or a folder in its place.
            if [ENOENT, ELOOP, EISDIR].contains(errno) { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFREG, try handle.readToEnd() ?? Data() == expected else { return false }
        guard ftruncate(descriptor, 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: contents)
        return true
    }

    /// Creates the file at `path` with `contents`; false when anything is there already.
    private static func create(_ contents: Data, at path: String) throws -> Bool {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).write(contentsOf: contents)
        return true
    }

    /// Opens `path` for reading when it is a regular file; the check is made on the opened file, so a
    /// link swapped in meanwhile is not followed.
    private static func openRegular(_ path: String) -> FileHandle? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
